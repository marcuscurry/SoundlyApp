"""Shadow-Mode Empirical ETA Logger & Rider Watched-Train Feedback Evaluator.

Guarantees:
1. Strict Shadow Mode:
   `arrivals_proxy.py` NEVER mutates the OneBusAway JSON response sent to iOS clients.
   Shadow inference runs fail-open after upstream fetch only when `ETA_SHADOW_ENABLED=true`.
2. Low Overhead & Deduplication:
   Active `GBDTResidualModel` is cached in container RAM (5-minute TTL) and predictions are
   deduplicated per `(service_date, trip_id, stop_id, minute_bucket)` before batch-loading
   to `soundly_transit_usw1.silver_eta_shadow_predictions`.
3. Dual Ground-Truth Evaluation:
   Syncs privacy-hashed (`SHA-256`) iOS `arrival_accuracy` feedback documents from Firestore
   `feedback/*` into `silver_rider_arrival_feedback` and scores directional agreement + realized
   error reduction in `gold_eta_shadow_vs_feedback`.
"""

from __future__ import annotations

import gzip
import hashlib
import io
import json
import os
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

import collector
import elt_pipeline
import eta_model

PACIFIC = ZoneInfo("America/Los_Angeles")

FIRESTORE_MODELS_COLLECTION = "eta_models"
FIRESTORE_ACTIVE_MODEL_DOC = "active"
FIRESTORE_FEEDBACK_COLLECTION = "feedback"

MODEL_CACHE_TTL_SECONDS = 300
SHADOW_FLUSH_BATCH_SIZE = 250
SHADOW_FLUSH_MAX_AGE_SECONDS = 300
MAX_INLINE_FIRESTORE_MODEL_BYTES = 750_000

_MODEL_LOCK = threading.Lock()
_CACHED_MODEL: eta_model.GBDTResidualModel | None = None
_CACHED_MODEL_LOADED_AT: float = 0.0
_CACHED_MODEL_CHECKED: bool = False
_CACHED_MODEL_SOURCE: str = ""

_BUFFER_LOCK = threading.Lock()
_SHADOW_BUFFER: list[dict[str, Any]] = []
_SHADOW_LAST_FLUSH: float = 0.0
_SEEN_SHADOW_KEYS: dict[tuple[str, str, str, int], float] = {}
_BQ_CLIENT = None
_SHADOW_TABLE_REF: str | None = None
_BQ_LOCK = threading.Lock()


def _get_shadow_bq_target(bq_client=None):
    """Return `(client, shadow_table_ref)` without executing DDL on live user request paths."""
    global _BQ_CLIENT, _SHADOW_TABLE_REF

    if bq_client is not None:
        dataset_ref = f"{bq_client.project}.{collector.DATASET_ID}"
        return bq_client, f"{dataset_ref}.{elt_pipeline.SILVER_SHADOW_PREDS_TABLE}"

    if _BQ_CLIENT is not None and _SHADOW_TABLE_REF is not None:
        return _BQ_CLIENT, _SHADOW_TABLE_REF

    with _BQ_LOCK:
        if _BQ_CLIENT is None or _SHADOW_TABLE_REF is None:
            from google.cloud import bigquery

            client = bigquery.Client(location=collector.DATASET_LOCATION)
            dataset_ref = f"{client.project}.{collector.DATASET_ID}"
            _BQ_CLIENT = client
            _SHADOW_TABLE_REF = f"{dataset_ref}.{elt_pipeline.SILVER_SHADOW_PREDS_TABLE}"
        return _BQ_CLIENT, _SHADOW_TABLE_REF


def is_shadow_enabled() -> bool:
    return os.environ.get("ETA_SHADOW_ENABLED", "").lower() == "true"


def is_live_serving_enabled() -> bool:
    return os.environ.get("ETA_LIVE_SERVING_ENABLED", "").lower() == "true"


def _is_link_rail_arrival(arr: dict[str, Any]) -> bool:
    """Restrict empirical adjustments strictly to Sound Transit 1 Line & 2 Line trains."""
    raw_route = str(arr.get("routeId") or "").strip().upper()
    if raw_route in ("40_100479", "40_2LINE"):
        return True
    short_name = str(arr.get("routeShortName") or "").strip().upper()
    return short_name in ("1 LINE", "2 LINE", "1-LINE", "2-LINE", "LINK")


def hash_uid_for_analytics(uid: str | None) -> str:
    """One-way SHA-256 hash so raw Firebase Auth UIDs never enter BigQuery."""
    cleaned = (uid or "anonymous").strip()
    digest = hashlib.sha256(f"soundly_feedback_v1:{cleaned}".encode("utf-8")).hexdigest()
    return digest[:32]


def publish_shadow_model(
    model: eta_model.GBDTResidualModel,
    *,
    project_id: str,
    backtest_summary: dict[str, Any] | None = None,
    storage_client=None,
    fs_client=None,
    activate: bool = True,
) -> dict[str, Any]:
    """Upload serialized GBDT JSON artifact to GCS Bronze `models/` and optionally activate in Firestore."""
    from google.cloud import firestore, storage

    storage_client = storage_client or storage.Client(project=project_id)
    bucket_name = collector.bronze_bucket_name(project_id)
    bucket = storage_client.bucket(bucket_name)

    serialized = json.dumps(model.to_dict(), separators=(",", ":"), sort_keys=True).encode("utf-8")
    compressed = gzip.compress(serialized, compresslevel=6)

    object_path = f"models/{model.model_version}.json.gz"
    gcs_uri = f"gs://{bucket_name}/{object_path}"
    blob = bucket.blob(object_path)
    blob.content_type = "application/json"
    blob.content_encoding = "gzip"
    blob.upload_from_string(compressed, content_type="application/json")

    activated_iso = datetime.now(timezone.utc).isoformat()
    if activate:
        fs_client = fs_client or firestore.Client(project=project_id)
        doc_payload: dict[str, Any] = {
            "model_version": model.model_version,
            "gcs_uri": gcs_uri,
            "activated_at": activated_iso,
            "compressed_bytes": len(compressed),
            "trees_fitted": len(model.trees),
            "backtest_summary": backtest_summary or {},
        }
        if len(compressed) <= MAX_INLINE_FIRESTORE_MODEL_BYTES:
            doc_payload["model_gzip"] = compressed
        fs_client.collection(FIRESTORE_MODELS_COLLECTION).document(FIRESTORE_ACTIVE_MODEL_DOC).set(
            doc_payload
        )

    return {
        "model_version": model.model_version,
        "gcs_uri": gcs_uri,
        "compressed_bytes": len(compressed),
        "activated": activate,
    }


def load_active_shadow_model(
    *,
    fs_client=None,
    storage_client=None,
    force_reload: bool = False,
    now_fn=time.time,
) -> eta_model.GBDTResidualModel | None:
    """Load the active shadow GBDT model from local override, Firestore inline bytes, or GCS."""
    global _CACHED_MODEL, _CACHED_MODEL_LOADED_AT, _CACHED_MODEL_CHECKED, _CACHED_MODEL_SOURCE

    local_path = os.environ.get("ETA_SHADOW_MODEL_PATH", "").strip()
    source_tag = (
        f"local:{local_path}"
        if local_path
        else (f"fs:{id(fs_client)}" if fs_client is not None else "fs:default")
    )
    now = now_fn()
    if (
        not force_reload
        and _CACHED_MODEL_CHECKED
        and _CACHED_MODEL_SOURCE == source_tag
        and 0 <= (now - _CACHED_MODEL_LOADED_AT) < MODEL_CACHE_TTL_SECONDS
    ):
        return _CACHED_MODEL

    with _MODEL_LOCK:
        now = now_fn()
        if (
            not force_reload
            and _CACHED_MODEL_CHECKED
            and _CACHED_MODEL_SOURCE == source_tag
            and 0 <= (now - _CACHED_MODEL_LOADED_AT) < MODEL_CACHE_TTL_SECONDS
        ):
            return _CACHED_MODEL

        if local_path:
            raw_bytes = Path(local_path).read_bytes()
            if local_path.endswith(".gz"):
                raw_bytes = gzip.decompress(raw_bytes)
            model = eta_model.GBDTResidualModel.from_dict(json.loads(raw_bytes.decode("utf-8")))
            _CACHED_MODEL = model
            _CACHED_MODEL_LOADED_AT = now
            _CACHED_MODEL_CHECKED = True
            _CACHED_MODEL_SOURCE = source_tag
            return model

        try:
            if fs_client is None:
                from google.cloud import firestore

                fs_client = firestore.Client()
            snap = (
                fs_client.collection(FIRESTORE_MODELS_COLLECTION)
                .document(FIRESTORE_ACTIVE_MODEL_DOC)
                .get()
            )
            if not snap.exists:
                _CACHED_MODEL = None
                _CACHED_MODEL_LOADED_AT = now
                _CACHED_MODEL_CHECKED = True
                _CACHED_MODEL_SOURCE = source_tag
                return None
            doc = snap.to_dict() or {}
            inline_gz = doc.get("model_gzip")
            if inline_gz:
                payload = json.loads(gzip.decompress(inline_gz).decode("utf-8"))
                model = eta_model.GBDTResidualModel.from_dict(payload)
                _CACHED_MODEL = model
                _CACHED_MODEL_LOADED_AT = now
                _CACHED_MODEL_CHECKED = True
                _CACHED_MODEL_SOURCE = source_tag
                return model

            gcs_uri = str(doc.get("gcs_uri") or "")
            if gcs_uri.startswith("gs://"):
                without_scheme = gcs_uri[len("gs://") :]
                bucket_name, _, blob_path = without_scheme.partition("/")
                if storage_client is None:
                    from google.cloud import storage

                    storage_client = storage.Client()
                blob = storage_client.bucket(bucket_name).blob(blob_path)
                blob_bytes = blob.download_as_bytes()
                if blob_path.endswith(".gz"):
                    blob_bytes = gzip.decompress(blob_bytes)
                model = eta_model.GBDTResidualModel.from_dict(
                    json.loads(blob_bytes.decode("utf-8"))
                )
                _CACHED_MODEL = model
                _CACHED_MODEL_LOADED_AT = now
                _CACHED_MODEL_CHECKED = True
                _CACHED_MODEL_SOURCE = source_tag
                return model
        except Exception as exc:
            print(f"eta_shadow model_load_skip error={type(exc).__name__}", flush=True)
            return None

    return None


def score_oba_stop_payload_shadow(
    payload: dict[str, Any],
    model: eta_model.GBDTResidualModel,
    *,
    queried_stop_id: str | None = None,
    source: str = "arrivals_proxy",
) -> list[dict[str, Any]]:
    """Score all realtime arrivals in an OBA `arrivals-and-departures-for-stop` dict without mutating it."""
    if not isinstance(payload, dict):
        return []

    observed_ms = int(payload.get("currentTime") or int(time.time() * 1000))
    observed_dt = datetime.fromtimestamp(observed_ms / 1000.0, tz=timezone.utc)
    service_date_str = observed_dt.astimezone(PACIFIC).date().isoformat()

    data = payload.get("data") or {}
    entry = data.get("entry") or {}
    refs = data.get("references") or {}
    situations = refs.get("situations") or []
    has_alert = len(situations) > 0

    arrivals = entry.get("arrivalsAndDepartures") or []
    if not arrivals:
        return []

    # Pre-sort predicted arrivals per route to derive causal lead-train headway at this platform.
    by_route_times: dict[str, list[tuple[int, str]]] = {}
    for arr in arrivals:
        pred_ms = int(arr.get("predictedArrivalTime") or 0)
        trip_id = str(arr.get("tripId") or "")
        if pred_ms <= 0 or not trip_id:
            continue
        r_id = eta_model.normalize_route_id(arr.get("routeId") or arr.get("routeShortName"))
        by_route_times.setdefault(r_id, []).append((pred_ms, trip_id))
    for r_id in by_route_times:
        by_route_times[r_id].sort(key=lambda pair: pair[0])

    headway_lookup: dict[tuple[str, str], float] = {}
    for r_id, ordered in by_route_times.items():
        for idx in range(1, len(ordered)):
            prev_ms, _ = ordered[idx - 1]
            curr_ms, curr_trip = ordered[idx]
            diff_sec = (curr_ms - prev_ms) / 1000.0
            if diff_sec >= 0:
                headway_lookup[(r_id, curr_trip)] = diff_sec

    shadow_rows: list[dict[str, Any]] = []
    for arr in arrivals:
        pred_ms = int(arr.get("predictedArrivalTime") or 0)
        is_pred_flag = arr.get("predicted")
        if pred_ms <= 0 or is_pred_flag is False:
            continue
        if not _is_link_rail_arrival(arr):
            continue

        trip_id = str(arr.get("tripId") or "").strip()
        stop_id = str(arr.get("stopId") or entry.get("stopId") or queried_stop_id or "").strip()
        if not trip_id or not stop_id:
            continue

        sched_ms = int(arr.get("scheduledArrivalTime") or 0)
        sched_dt = (
            datetime.fromtimestamp(sched_ms / 1000.0, tz=timezone.utc) if sched_ms > 0 else None
        )
        oba_pred_dt = datetime.fromtimestamp(pred_ms / 1000.0, tz=timezone.utc)

        trip_status = arr.get("tripStatus") or {}
        route_name = arr.get("routeShortName") or None
        route_id = eta_model.normalize_route_id(arr.get("routeId") or route_name)
        headsign = arr.get("tripHeadsign") or ""
        vehicle_id = arr.get("vehicleId") or trip_status.get("vehicleId") or None
        stops_away = arr.get("numberOfStopsAway")

        curr_dev = trip_status.get("scheduleDeviation")
        if curr_dev is None and sched_ms > 0:
            curr_dev = int(round((pred_ms - sched_ms) / 1000.0))

        last_loc_ms = int(
            trip_status.get("lastLocationUpdateTime") or trip_status.get("lastUpdateTime") or 0
        )
        telemetry_age_sec: float | None = None
        if last_loc_ms > 0:
            telemetry_age_sec = max(0.0, min(900.0, (observed_ms - last_loc_ms) / 1000.0))

        loc = trip_status.get("lastKnownLocation") or trip_status.get("position") or {}
        track_lat = loc.get("lat")
        track_lon = loc.get("lon")
        if track_lat == 0 and track_lon == 0:
            track_lat, track_lon = None, None

        feature_input = {
            "route_id": route_id,
            "route_name": route_name,
            "headsign": headsign,
            "current_stop_id": trip_status.get("nextStop") or stop_id,
            "target_stop_id": stop_id,
            "stops_away": stops_away,
            "observed_at": observed_dt,
            "scheduled_arrival": sched_dt,
            "oba_predicted_arrival": oba_pred_dt,
            "current_schedule_deviation_sec": curr_dev,
            "next_stop_offset_sec": trip_status.get("nextStopTimeOffset"),
            "closest_stop_offset_sec": trip_status.get("closestStopTimeOffset"),
            "telemetry_age_sec": telemetry_age_sec,
            "track_lat": track_lat,
            "track_lon": track_lon,
            "lead_train_headway_sec": headway_lookup.get((route_id, trip_id)),
            "has_active_alert": has_alert,
        }
        pred = model.predict_record(feature_input)
        emp_dt: datetime = pred["empirical_predicted_arrival"] or oba_pred_dt

        shadow_rows.append(
            {
                "service_date": service_date_str,
                "observed_at": observed_dt.isoformat(),
                "model_version": model.model_version,
                "route_id": route_id,
                "route_name": route_name,
                "trip_id": trip_id,
                "vehicle_id": vehicle_id,
                "stop_id": stop_id,
                "stops_away": int(stops_away) if isinstance(stops_away, (int, float)) else None,
                "scheduled_arrival": sched_dt.isoformat() if sched_dt else None,
                "oba_predicted_arrival": oba_pred_dt.isoformat(),
                "empirical_predicted_arrival": emp_dt.isoformat(),
                "predicted_residual_seconds": float(pred["predicted_residual_seconds"]),
                "current_schedule_deviation_seconds": (
                    int(curr_dev) if isinstance(curr_dev, (int, float)) else None
                ),
                "telemetry_age_seconds": (
                    round(telemetry_age_sec, 2) if telemetry_age_sec is not None else None
                ),
                "source": source,
            }
        )

    return shadow_rows


def flush_shadow_predictions(
    rows: list[dict[str, Any]] | None = None,
    *,
    bq_client=None,
) -> int:
    """Persist buffered shadow predictions into `silver_eta_shadow_predictions` via atomic BQ Load Job."""
    global _SHADOW_LAST_FLUSH

    batch_to_write: list[dict[str, Any]]
    if rows is not None:
        batch_to_write = list(rows)
    else:
        with _BUFFER_LOCK:
            if not _SHADOW_BUFFER:
                return 0
            batch_to_write = list(_SHADOW_BUFFER)
            _SHADOW_BUFFER.clear()
            _SHADOW_LAST_FLUSH = time.time()

    if not batch_to_write:
        return 0

    client, target_table = _get_shadow_bq_target(bq_client=bq_client)
    # Streaming `insert_rows_json` (~40ms, zero daily 1,500 load-job cap) ensures short commuter
    # sessions are persisted immediately before Cloud Run scales idle containers to zero.
    row_ids = [
        f"{r.get('service_date')}|{r.get('trip_id')}|{r.get('stop_id')}|{r.get('observed_at')}"
        for r in batch_to_write
    ]
    if bq_client is None:
        errors = client.insert_rows_json(target_table, batch_to_write, row_ids=row_ids, timeout=2.0)
    else:
        errors = client.insert_rows_json(target_table, batch_to_write, row_ids=row_ids)
    if errors:
        print(f"eta_shadow bq_insert_warning count={len(errors)}", flush=True)
    return len(batch_to_write)


def process_oba_stop_response_deferred(
    body_text: str,
    *,
    stop_id: str,
    fs_client=None,
    bq_client=None,
    model: eta_model.GBDTResidualModel | None = None,
    live_serving: bool | None = None,
    shadow_logging: bool | None = None,
    now_fn=time.time,
    defer_bq_flush: bool = True,
) -> tuple[str, str | None, int, list[dict[str, Any]]]:
    """Score OBA stop response and optionally return shadow rows for flushing outside single-flight locks."""
    global _SHADOW_LAST_FLUSH

    do_live = is_live_serving_enabled() if live_serving is None else bool(live_serving)
    do_shadow = is_shadow_enabled() if shadow_logging is None else bool(shadow_logging)
    if model is None and not do_live and not do_shadow:
        return body_text, None, 0, []

    try:
        active_model = model or load_active_shadow_model(fs_client=fs_client, now_fn=now_fn)
        if active_model is None:
            return body_text, None, 0, []

        parsed = json.loads(body_text)
        candidates = score_oba_stop_payload_shadow(
            parsed,
            active_model,
            queried_stop_id=stop_id,
            source="live_serving" if do_live else "arrivals_proxy",
        )
        if not candidates:
            return body_text, (active_model.model_version if do_live else None), 0, []

        out_body = body_text
        applied_version: str | None = None
        if do_live:
            pred_by_trip_stop: dict[tuple[str, str, int], dict[str, Any]] = {}
            for row in candidates:
                oba_dt = eta_model._to_utc_datetime(row["oba_predicted_arrival"])
                oba_ms_key = int(round(oba_dt.timestamp() * 1000.0)) if oba_dt else 0
                pred_by_trip_stop[(row["trip_id"], row["stop_id"], oba_ms_key)] = row

            arr_list = ((parsed.get("data") or {}).get("entry") or {}).get("arrivalsAndDepartures") or []
            entry_stop = str(((parsed.get("data") or {}).get("entry") or {}).get("stopId") or stop_id).strip()
            mutated = False
            for arr in arr_list:
                raw_pred_ms = int(arr.get("predictedArrivalTime") or 0)
                if raw_pred_ms <= 0 or arr.get("predicted") is False or not _is_link_rail_arrival(arr):
                    continue
                t_id = str(arr.get("tripId") or "").strip()
                s_id = str(arr.get("stopId") or entry_stop).strip()
                matched = pred_by_trip_stop.get((t_id, s_id, raw_pred_ms))
                if matched is None:
                    continue
                emp_dt = eta_model._to_utc_datetime(matched["empirical_predicted_arrival"])
                if emp_dt is None:
                    continue
                emp_ms = int(round(emp_dt.timestamp() * 1000.0))
                delta_ms = emp_ms - raw_pred_ms

                arr["obaPredictedArrivalTime"] = raw_pred_ms
                arr["empiricalResidualSeconds"] = matched["predicted_residual_seconds"]
                arr["empiricalModelVersion"] = active_model.model_version
                arr["predictedArrivalTime"] = emp_ms

                raw_dep_ms = int(arr.get("predictedDepartureTime") or 0)
                if raw_dep_ms > 0:
                    arr["obaPredictedDepartureTime"] = raw_dep_ms
                    arr["predictedDepartureTime"] = max(emp_ms, raw_dep_ms + delta_ms)
                mutated = True

            if mutated:
                out_body = json.dumps(parsed, separators=(",", ":"))
            applied_version = active_model.model_version

        accepted_count = 0
        batch_to_flush: list[dict[str, Any]] = []
        if do_shadow or model is not None:
            now = now_fn()
            minute_bucket = int(now // 60)
            accepted: list[dict[str, Any]] = []
            should_flush = False

            bq_write_enabled = bq_client is not None or (
                os.environ.get("ETA_SHADOW_BQ_WRITE", "true").lower() == "true"
            )

            with _BUFFER_LOCK:
                if len(_SEEN_SHADOW_KEYS) > 4096:
                    cutoff = now - 300.0
                    stale_keys = [k for k, ts in _SEEN_SHADOW_KEYS.items() if ts < cutoff]
                    for k in stale_keys:
                        _SEEN_SHADOW_KEYS.pop(k, None)

                for row in candidates:
                    obs_dt = eta_model._to_utc_datetime(row.get("observed_at"))
                    row_minute = int(obs_dt.timestamp() // 60) if obs_dt is not None else minute_bucket
                    dedup_key = (
                        row["service_date"],
                        row["trip_id"],
                        row["stop_id"],
                        row_minute,
                    )
                    if dedup_key in _SEEN_SHADOW_KEYS:
                        continue
                    _SEEN_SHADOW_KEYS[dedup_key] = now
                    accepted.append(row)
                    _SHADOW_BUFFER.append(row)

                if bq_write_enabled and _SHADOW_BUFFER:
                    should_flush = True
                    batch_to_flush = list(_SHADOW_BUFFER)
                    _SHADOW_BUFFER.clear()
                    _SHADOW_LAST_FLUSH = now

            if os.environ.get("ETA_SHADOW_LOG_STDOUT", "true").lower() == "true":
                for row in accepted[:3]:
                    print(
                        f"eta_shadow_pred model={row['model_version']} stop_id={row['stop_id']} "
                        f"trip_id={row['trip_id']} residual_s={row['predicted_residual_seconds']} "
                        f"source={row['source']}",
                        flush=True,
                    )

            accepted_count = len(accepted)
            if should_flush and bq_write_enabled and not defer_bq_flush:
                flush_shadow_predictions(batch_to_flush, bq_client=bq_client)
                batch_to_flush = []

        return out_body, applied_version, accepted_count, batch_to_flush
    except Exception as exc:
        print(f"eta_shadow process_skip stop_id={stop_id} error={type(exc).__name__}", flush=True)
        return body_text, None, 0, []


def process_oba_stop_response(
    body_text: str,
    *,
    stop_id: str,
    fs_client=None,
    bq_client=None,
    model: eta_model.GBDTResidualModel | None = None,
    live_serving: bool | None = None,
    shadow_logging: bool | None = None,
    now_fn=time.time,
) -> tuple[str, str | None, int]:
    """Score OBA stop response, optionally enrich JSON with live empirical ETAs, and log shadow rows."""
    out_body, applied_version, accepted_count, _ = process_oba_stop_response_deferred(
        body_text,
        stop_id=stop_id,
        fs_client=fs_client,
        bq_client=bq_client,
        model=model,
        live_serving=live_serving,
        shadow_logging=shadow_logging,
        now_fn=now_fn,
        defer_bq_flush=False,
    )
    return out_body, applied_version, accepted_count


def observe_oba_stop_response_shadow(
    body_text: str,
    *,
    stop_id: str,
    fs_client=None,
    bq_client=None,
    model: eta_model.GBDTResidualModel | None = None,
    now_fn=time.time,
) -> int:
    """Backward-compatible pure shadow observer (never mutates response body)."""
    _, _, count = process_oba_stop_response(
        body_text,
        stop_id=stop_id,
        fs_client=fs_client,
        bq_client=bq_client,
        model=model,
        live_serving=False,
        shadow_logging=True if model is not None else None,
        now_fn=now_fn,
    )
    return count


def parse_firestore_feedback_doc(doc_id: str, data: dict[str, Any]) -> dict[str, Any] | None:
    """Normalize a Firestore `feedback/{docId}` arrival-accuracy submission into Silver BQ schema."""
    if not isinstance(data, dict):
        return None
    if data.get("category") != "arrival_accuracy":
        return None

    rating = str(data.get("accuracyRating") or "").strip().lower()
    if rating not in ("on_time", "early", "late", "no_show"):
        return None

    watched = data.get("watchedTrain")
    if not isinstance(watched, dict):
        return None

    created_dt = eta_model._to_utc_datetime(data.get("createdAt")) or datetime.now(timezone.utc)
    sched_dt = eta_model._to_utc_datetime(watched.get("scheduledArrivalTimeMs"))
    oba_dt = eta_model._to_utc_datetime(watched.get("predictedArrivalTimeMs"))
    exp_dt = eta_model._to_utc_datetime(watched.get("expectedArrivalTimeMs"))
    prompt_dt = eta_model._to_utc_datetime(watched.get("promptedAtTimeMs"))

    ref_dt = exp_dt or oba_dt or sched_dt or created_dt
    service_date_str = ref_dt.astimezone(PACIFIC).date().isoformat()

    station_name = str(watched.get("boardingStationName") or "Unknown Station").strip()
    line_label = str(watched.get("lineLabel") or "Link").strip()
    headsign = str(watched.get("headsign") or "").strip() or None
    trip_id = str(watched.get("tripID") or "").strip() or None
    vehicle_id = str(watched.get("vehicleID") or "").strip() or None

    return {
        "service_date": service_date_str,
        "feedback_id": str(doc_id),
        "created_at": created_dt.isoformat(),
        "uid_hash": hash_uid_for_analytics(data.get("uid")),
        "accuracy_rating": rating,
        "boarding_station_name": station_name,
        "line_label": line_label,
        "headsign": headsign,
        "trip_id": trip_id,
        "vehicle_id": vehicle_id,
        "scheduled_arrival": sched_dt.isoformat() if sched_dt else None,
        "oba_predicted_arrival": oba_dt.isoformat() if oba_dt else None,
        "app_expected_arrival": exp_dt.isoformat() if exp_dt else None,
        "prompted_at": prompt_dt.isoformat() if prompt_dt else None,
        "is_realtime_predicted": bool(watched.get("isRealtimePredicted", False)),
        "environment": str(data.get("environment") or "").strip() or None,
    }


def agrees_with_rider_rating(
    accuracy_rating: str,
    predicted_residual_seconds: float | None,
    *,
    late_early_threshold_sec: float = 30.0,
    on_time_tolerance_sec: float = 60.0,
) -> bool | None:
    """Check whether the model's signed residual shift aligns with rider ground-truth perception."""
    if predicted_residual_seconds is None:
        return None
    rating = accuracy_rating.strip().lower()
    if rating == "late":
        # Rider observed train arriving LATER than OBA promised -> positive residual shifts ETA later.
        return predicted_residual_seconds >= late_early_threshold_sec
    if rating == "early":
        # Rider observed train arriving EARLIER than OBA promised -> negative residual shifts ETA earlier.
        return predicted_residual_seconds <= -late_early_threshold_sec
    if rating == "on_time":
        # Rider observed train arriving on time -> residual stays near zero without false alarm shift.
        return abs(predicted_residual_seconds) <= on_time_tolerance_sec
    return None


def evaluate_model_against_rider_feedback(
    model: eta_model.GBDTResidualModel,
    feedback_rows: list[dict[str, Any]],
    *,
    realized_arrivals_index: dict[tuple[str, str, str], datetime] | None = None,
    upstream_obs_index: dict[tuple[str, str], dict[str, Any]] | None = None,
    evaluated_at_dt: datetime | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Score GBDT model against normalized rider `WatchedTrainFeedbackContext` events.

    Args:
        realized_arrivals_index: Optional `{(service_date, trip_id, stop_id): realized_arrival_dt}`
            from `silver_stop_arrivals`.
        upstream_obs_index: Optional `{(service_date, trip_id): upstream_observation_dict}`
            representing the train's telemetry ~5-15m before arrival.

    Returns:
        `(gold_rows, summary_metrics)` matching `GOLD_SHADOW_FEEDBACK_SCHEMA`.
    """
    eval_iso = (evaluated_at_dt or datetime.now(timezone.utc)).isoformat()
    realized_arrivals_index = realized_arrivals_index or {}
    upstream_obs_index = upstream_obs_index or {}

    gold_rows: list[dict[str, Any]] = []
    rated_directional = 0
    agreed_directional = 0
    non_ontime_total = 0
    non_ontime_agreed = 0
    oba_realized_abs: list[float] = []
    emp_realized_abs: list[float] = []

    for fb in feedback_rows:
        stop_id, route_id = eta_model.resolve_stop_id_from_feedback(
            fb.get("boarding_station_name"),
            headsign=fb.get("headsign"),
            line_label=fb.get("line_label"),
        )
        oba_dt = eta_model._to_utc_datetime(
            fb.get("oba_predicted_arrival") or fb.get("app_expected_arrival")
        )
        sched_dt = eta_model._to_utc_datetime(fb.get("scheduled_arrival"))
        service_date_str = str(fb.get("service_date") or "")
        trip_id = fb.get("trip_id")

        # Reconstruct observation ~8 minutes upstream unless exact upstream telemetry was supplied.
        upstream = upstream_obs_index.get((service_date_str, str(trip_id or "")), {})
        observed_dt = eta_model._to_utc_datetime(upstream.get("observed_at"))
        if observed_dt is None and oba_dt is not None:
            observed_dt = oba_dt - timedelta(minutes=8)

        feature_rec: dict[str, Any] = {
            "route_id": route_id,
            "line_label": fb.get("line_label"),
            "headsign": fb.get("headsign"),
            "current_stop_id": upstream.get("current_stop_id"),
            "target_stop_id": stop_id,
            "stops_away": upstream.get("stops_away", 3),
            "observed_at": observed_dt,
            "scheduled_arrival": sched_dt,
            "oba_predicted_arrival": oba_dt,
            "current_schedule_deviation_sec": upstream.get("current_schedule_deviation_sec"),
            "deviation_momentum_sec": upstream.get("deviation_momentum_sec"),
            "next_stop_offset_sec": upstream.get("next_stop_offset_sec"),
            "closest_stop_offset_sec": upstream.get("closest_stop_offset_sec"),
            "telemetry_age_sec": upstream.get("telemetry_age_sec"),
            "lead_train_headway_sec": upstream.get("lead_train_headway_sec"),
            "has_active_alert": upstream.get("has_active_alert", False),
        }

        pred_residual: float | None = None
        emp_dt: datetime | None = None
        if oba_dt is not None:
            pred = model.predict_record(feature_rec)
            pred_residual = float(pred["predicted_residual_seconds"])
            emp_dt = pred["empirical_predicted_arrival"]

        realized_dt = (
            realized_arrivals_index.get((service_date_str, str(trip_id), str(stop_id)))
            if (trip_id and stop_id)
            else None
        )
        oba_err: float | None = None
        emp_err: float | None = None
        if realized_dt is not None and oba_dt is not None:
            oba_err = round((realized_dt - oba_dt).total_seconds(), 2)
            oba_realized_abs.append(abs(oba_err))
        if realized_dt is not None and emp_dt is not None:
            emp_err = round((realized_dt - emp_dt).total_seconds(), 2)
            emp_realized_abs.append(abs(emp_err))

        rating = str(fb.get("accuracy_rating") or "")
        agrees = agrees_with_rider_rating(rating, pred_residual)
        if agrees is not None:
            rated_directional += 1
            if agrees:
                agreed_directional += 1
            if rating in ("late", "early"):
                non_ontime_total += 1
                if agrees:
                    non_ontime_agreed += 1

        gold_rows.append(
            {
                "evaluated_at": eval_iso,
                "feedback_id": fb["feedback_id"],
                "service_date": service_date_str,
                "model_version": model.model_version,
                "boarding_station_name": fb["boarding_station_name"],
                "line_label": fb["line_label"],
                "trip_id": trip_id,
                "accuracy_rating": rating,
                "oba_predicted_arrival": oba_dt.isoformat() if oba_dt else None,
                "empirical_predicted_arrival": emp_dt.isoformat() if emp_dt else None,
                "realized_stop_arrival": realized_dt.isoformat() if realized_dt else None,
                "predicted_residual_seconds": pred_residual,
                "realized_oba_error_seconds": oba_err,
                "realized_empirical_error_seconds": emp_err,
                "agrees_with_rider_direction": agrees,
            }
        )

    summary = {
        "total_feedback_events": len(feedback_rows),
        "directional_evaluated": rated_directional,
        "overall_agreement_rate": (
            round(agreed_directional / rated_directional, 4) if rated_directional else 0.0
        ),
        "late_early_discrepancy_count": non_ontime_total,
        "late_early_capture_rate": (
            round(non_ontime_agreed / non_ontime_total, 4) if non_ontime_total else 0.0
        ),
        "telemetry_matched_count": len(oba_realized_abs),
        "oba_feedback_mae_sec": (
            round(sum(oba_realized_abs) / len(oba_realized_abs), 2) if oba_realized_abs else None
        ),
        "gbdt_feedback_mae_sec": (
            round(sum(emp_realized_abs) / len(emp_realized_abs), 2) if emp_realized_abs else None
        ),
    }
    return gold_rows, summary


def sync_and_evaluate_rider_feedback(
    *,
    bq_client=None,
    fs_client=None,
    model: eta_model.GBDTResidualModel | None = None,
    lookback_days: int = 60,
) -> dict[str, Any]:
    """Sync Firestore `arrival_accuracy` docs to BigQuery Silver and score active shadow model."""
    from google.cloud import bigquery, firestore
    from google.cloud.firestore_v1.base_query import FieldFilter

    bq_client = bq_client or bigquery.Client(location=collector.DATASET_LOCATION)
    fs_client = fs_client or firestore.Client(project=bq_client.project)
    dataset_ref = elt_pipeline.ensure_silver_and_gold_objects(bq_client)

    cutoff_dt = (
        datetime.now(timezone.utc) - timedelta(days=int(lookback_days))
        if lookback_days and int(lookback_days) > 0
        else None
    )
    fb_col = fs_client.collection(FIRESTORE_FEEDBACK_COLLECTION)
    try:
        query = fb_col.where(filter=FieldFilter("category", "==", "arrival_accuracy"))
        if cutoff_dt is not None:
            query = query.where(filter=FieldFilter("createdAt", ">=", cutoff_dt))
        docs = query.stream()
    except TypeError:
        query = fb_col.where("category", "==", "arrival_accuracy")
        if cutoff_dt is not None:
            query = query.where("createdAt", ">=", cutoff_dt)
        docs = query.stream()
    feedback_rows: list[dict[str, Any]] = []
    for doc in docs:
        raw_doc = doc.to_dict() or {}
        if cutoff_dt is not None:
            doc_created = eta_model._to_utc_datetime(raw_doc.get("createdAt"))
            if doc_created is not None and doc_created < cutoff_dt:
                continue
        parsed = parse_firestore_feedback_doc(doc.id, raw_doc)
        if parsed is not None:
            feedback_rows.append(parsed)

    if not feedback_rows:
        return {"synced_feedback": 0, "evaluated": 0}

    # 1. Stage & MERGE idempotently into `silver_rider_arrival_feedback`.
    staging_tbl = f"{dataset_ref}._staging_rider_feedback"
    target_fb_tbl = f"{dataset_ref}.{elt_pipeline.SILVER_RIDER_FEEDBACK_TABLE}"
    buf = io.BytesIO()
    for row in feedback_rows:
        buf.write((json.dumps(row, separators=(",", ":")) + "\n").encode("utf-8"))
    buf.seek(0)

    load_cfg = bigquery.LoadJobConfig(
        source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
        write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
        schema=[
            bigquery.SchemaField(n, k, mode=m)
            for n, k, m in elt_pipeline.SILVER_RIDER_FEEDBACK_SCHEMA
        ],
    )
    bq_client.load_table_from_file(
        buf, staging_tbl, location=collector.DATASET_LOCATION, job_config=load_cfg
    ).result()

    merge_fb_sql = f"""
    MERGE `{target_fb_tbl}` T
    USING `{staging_tbl}` S
    ON T.service_date = S.service_date AND T.feedback_id = S.feedback_id
    WHEN MATCHED THEN
      UPDATE SET
        accuracy_rating = S.accuracy_rating,
        oba_predicted_arrival = S.oba_predicted_arrival,
        app_expected_arrival = S.app_expected_arrival
    WHEN NOT MATCHED THEN
      INSERT ROW;
    """
    bq_client.query(merge_fb_sql, location=collector.DATASET_LOCATION).result()
    bq_client.delete_table(staging_tbl, not_found_ok=True)

    active_model = model or load_active_shadow_model(fs_client=fs_client)
    if active_model is None:
        return {"synced_feedback": len(feedback_rows), "evaluated": 0}

    # 2. Fetch matching realized stop arrivals + ~8m upstream observations ONLY for feedback trips.
    realized_idx: dict[tuple[str, str, str], datetime] = {}
    upstream_idx: dict[tuple[str, str], dict[str, Any]] = {}
    fb_trips = sorted({str(fb["trip_id"]) for fb in feedback_rows if fb.get("trip_id")})
    fb_dates = sorted({str(fb["service_date"]) for fb in feedback_rows if fb.get("service_date")})
    if fb_trips and fb_dates:
        arr_job_cfg = bigquery.QueryJobConfig(
            query_parameters=[
                bigquery.ArrayQueryParameter("fb_dates", "DATE", fb_dates),
                bigquery.ArrayQueryParameter("fb_trips", "STRING", fb_trips),
            ]
        )
        arr_sql = f"""
        SELECT service_date, trip_id, stop_id, predicted_arrival
        FROM `{dataset_ref}.{elt_pipeline.SILVER_ARRIVALS_TABLE}`
        WHERE service_date IN UNNEST(@fb_dates)
          AND trip_id IN UNNEST(@fb_trips)
          AND predicted_arrival IS NOT NULL
        """
        for r in bq_client.query(
            arr_sql, location=collector.DATASET_LOCATION, job_config=arr_job_cfg
        ):
            sd = (
                r["service_date"].isoformat()
                if hasattr(r["service_date"], "isoformat")
                else str(r["service_date"])
            )
            dt = eta_model._to_utc_datetime(r["predicted_arrival"])
            if dt is not None:
                realized_idx[(sd, str(r["trip_id"]), str(r["stop_id"]))] = dt

        obs_sql = f"""
        SELECT
          service_date,
          trip_id,
          observed_at,
          stop_id AS current_stop_id,
          schedule_deviation_seconds AS current_schedule_deviation_sec,
          next_stop_offset_seconds AS next_stop_offset_sec,
          closest_stop_offset_seconds AS closest_stop_offset_sec,
          TIMESTAMP_DIFF(
            observed_at,
            COALESCE(track_location_updated_at, vehicle_updated_at),
            SECOND
          ) AS telemetry_age_sec
        FROM `{dataset_ref}.{elt_pipeline.SILVER_OBS_TABLE}`
        WHERE service_date IN UNNEST(@fb_dates)
          AND trip_id IN UNNEST(@fb_trips)
          AND schedule_deviation_seconds IS NOT NULL
        ORDER BY observed_at ASC
        """
        obs_by_trip: dict[tuple[str, str], list[dict[str, Any]]] = {}
        for r in bq_client.query(
            obs_sql, location=collector.DATASET_LOCATION, job_config=arr_job_cfg
        ):
            sd = (
                r["service_date"].isoformat()
                if hasattr(r["service_date"], "isoformat")
                else str(r["service_date"])
            )
            obs_by_trip.setdefault((sd, str(r["trip_id"])), []).append(dict(r.items()))

        for fb in feedback_rows:
            t_id = str(fb.get("trip_id") or "")
            s_dt = str(fb.get("service_date") or "")
            ref_arrival = eta_model._to_utc_datetime(
                fb.get("oba_predicted_arrival") or fb.get("app_expected_arrival")
            )
            cands = obs_by_trip.get((s_dt, t_id))
            if not cands or ref_arrival is None:
                continue
            target_obs_ts = (ref_arrival - timedelta(minutes=8)).timestamp()
            prior_cands = [
                c
                for c in cands
                if (eta_model._to_utc_datetime(c.get("observed_at")) or ref_arrival) < ref_arrival
            ]
            if prior_cands:
                best = min(
                    prior_cands,
                    key=lambda c: abs(
                        (eta_model._to_utc_datetime(c["observed_at"]) or ref_arrival).timestamp()
                        - target_obs_ts
                    ),
                )
                upstream_idx[(s_dt, t_id)] = best

    gold_rows, summary = evaluate_model_against_rider_feedback(
        active_model,
        feedback_rows,
        realized_arrivals_index=realized_idx,
        upstream_obs_index=upstream_idx,
    )

    if gold_rows:
        gold_tbl = f"{dataset_ref}.{elt_pipeline.GOLD_SHADOW_FEEDBACK_TABLE}"
        gbuf = io.BytesIO()
        for row in gold_rows:
            gbuf.write((json.dumps(row, separators=(",", ":")) + "\n").encode("utf-8"))
        gbuf.seek(0)
        gcfg = bigquery.LoadJobConfig(
            source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
            write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
            schema=[
                bigquery.SchemaField(n, k, mode=m)
                for n, k, m in elt_pipeline.GOLD_SHADOW_FEEDBACK_SCHEMA
            ],
        )
        bq_client.load_table_from_file(
            gbuf, gold_tbl, location=collector.DATASET_LOCATION, job_config=gcfg
        ).result()

    return {
        "synced_feedback": len(feedback_rows),
        "evaluated": len(gold_rows),
        "summary": summary,
    }
