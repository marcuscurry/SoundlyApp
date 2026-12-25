"""Bronze ELT Ingestor for Puget Sound Link Light Rail (1 Line & 2 Line).

Architecture:
1. Extract: Polls OneBusAway `trips-for-route` concurrently for both `40_100479` (1 Line)
   and `40_2LINE` (2 Line) so isolated Eastside 2 Line service is never missed.
2. Load (GCS Bronze): Persists unmodified gzipped NDJSON batches to
   `gs://<project>-transit-bronze/oba_trips/dt=YYYY-MM-DD/hr=HH/...` in `us-west1`
   with deterministic `batch_id` (UUIDv5) for infinite replayability.
3. Load (BigQuery Bronze): Runs an atomic BigQuery Load Job from GCS (or in-memory
   NDJSON fallback) into `soundly_transit_usw1.bronze_oba_raw_batches` (`us-west1`)—
   100% free in BigQuery and strictly atomic (all rows commit or none do).

`parse_observations` is preserved for unit testing, local inspection, and legacy compatibility.
"""

from __future__ import annotations

import concurrent.futures
import gzip
import io
import json
import os
import re
import time
import urllib.parse
import uuid
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

import requests

OBA_BASE_URL = "https://api.pugetsound.onebusaway.org/api/where"
SOUNDLY_USER_AGENT = "SoundlyTransit/1.0 (+https://www.rozar.net/soundly; support@rozar.net)"
DEFAULT_COLLECT_ROUTE_IDS = ("40_100479", "40_2LINE")
COLLECT_ROUTE_ID = os.environ.get("COLLECT_ROUTE_ID", "40_100479")
REQUEST_TIMEOUT_SECONDS = 15
PACIFIC = ZoneInfo("America/Los_Angeles")

# Deterministic namespace for idempotent Bronze batch IDs.
SOUNDLY_BATCH_NAMESPACE = uuid.UUID("7f9c2a14-6e8b-4d3a-9b51-2c8d4e10f6a2")

GCP_REGION = os.environ.get("SOUNDLY_GCP_REGION", "us-west1")
DATASET_ID = os.environ.get("BQ_DATASET", "soundly_transit_usw1")
DATASET_LOCATION = os.environ.get("BQ_LOCATION", GCP_REGION)
BRONZE_BUCKET_SUFFIX = os.environ.get("BRONZE_BUCKET_SUFFIX", "transit-bronze")

BRONZE_RAW_TABLE_ID = "bronze_oba_raw_batches"
LEGACY_OBSERVATIONS_TABLE_ID = "arrival_observations"
VIEW_ID = "stop_arrivals"
BRONZE_RETENTION_DAYS = 90
GCS_COLDLINE_AGE_DAYS = 30
GCS_DELETE_AGE_DAYS = 365

BRONZE_RAW_SCHEMA = [
    ("batch_id", "STRING", "REQUIRED"),
    ("ingested_at", "TIMESTAMP", "REQUIRED"),
    ("oba_current_time", "TIMESTAMP", "REQUIRED"),
    ("service_date_pt", "DATE", "REQUIRED"),
    ("queried_route_id", "STRING", "REQUIRED"),
    ("gcs_uri", "STRING", "REQUIRED"),
    ("trip_count", "INT64", "REQUIRED"),
    ("situation_count", "INT64", "REQUIRED"),
    ("raw_payload", "JSON", "REQUIRED"),
]

# Preserved schema for parsed observations (`silver_trip_observations` / legacy backfill).
SCHEMA = [
    ("service_date", "DATE", "REQUIRED"),
    ("observed_at", "TIMESTAMP", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("route_name", "STRING", "NULLABLE"),
    ("trip_id", "STRING", "REQUIRED"),
    ("direction_id", "STRING", "NULLABLE"),
    ("headsign", "STRING", "NULLABLE"),
    ("vehicle_id", "STRING", "NULLABLE"),
    ("stop_id", "STRING", "REQUIRED"),
    ("stop_name", "STRING", "NULLABLE"),
    ("scheduled_arrival", "TIMESTAMP", "NULLABLE"),
    ("predicted_arrival", "TIMESTAMP", "NULLABLE"),
    ("schedule_deviation_seconds", "INT64", "NULLABLE"),
    ("next_stop_offset_seconds", "INT64", "NULLABLE"),
    ("lat", "FLOAT64", "NULLABLE"),
    ("lon", "FLOAT64", "NULLABLE"),
    ("vehicle_updated_at", "TIMESTAMP", "NULLABLE"),
]


def configured_route_ids() -> list[str]:
    """Return deduplicated list of OneBusAway route IDs to poll."""
    raw_multi = os.environ.get("COLLECT_ROUTE_IDS", "")
    if raw_multi.strip():
        seen: list[str] = []
        for part in raw_multi.split(","):
            cleaned = part.strip()
            if cleaned and cleaned not in seen:
                seen.append(cleaned)
        if seen:
            return seen

    if "COLLECT_ROUTE_ID" in os.environ:
        single = os.environ["COLLECT_ROUTE_ID"].strip()
        if single:
            return [single]

    return list(DEFAULT_COLLECT_ROUTE_IDS)


def compute_batch_id(poll_minute_epoch: int, route_id: str) -> str:
    """Deterministic UUIDv5 per (UTC minute, route_id) so retries remain identifiable."""
    return str(uuid.uuid5(SOUNDLY_BATCH_NAMESPACE, f"oba_trips:{poll_minute_epoch}:{route_id}"))


def bronze_bucket_name(project_id: str) -> str:
    explicit = os.environ.get("BRONZE_BUCKET_NAME", "").strip()
    if explicit:
        return explicit
    return f"{project_id}-{BRONZE_BUCKET_SUFFIX}"


_URL_KEY_PARAM_RE = re.compile(r"([?&]key=)[^&\s\"']+", re.IGNORECASE)


def redact_secrets(text: str, secret: str = "") -> str:
    sanitized = _URL_KEY_PARAM_RE.sub(r"\1[REDACTED]", text)
    if secret:
        sanitized = sanitized.replace(secret, "[REDACTED]")
    return sanitized


def fetch_trips_for_route(api_key: str, route_id: str = COLLECT_ROUTE_ID) -> dict:
    encoded_route_id = urllib.parse.quote(route_id, safe="")
    try:
        resp = requests.get(
            f"{OBA_BASE_URL}/trips-for-route/{encoded_route_id}.json",
            params={"key": api_key, "includeStatus": "true", "includeSchedule": "true"},
            headers={"User-Agent": SOUNDLY_USER_AGENT},
            timeout=REQUEST_TIMEOUT_SECONDS,
        )
        resp.raise_for_status()
        return resp.json()
    except Exception as exc:
        safe_msg = redact_secrets(str(exc), api_key)
        raise RuntimeError(
            f"OneBusAway trips-for-route failed for {route_id} ({type(exc).__name__}): {safe_msg}"
        ) from None


def fetch_all_routes(api_key: str, route_ids: list[str] | None = None) -> dict[str, dict]:
    """Fetch multiple OneBusAway routes concurrently, returning {route_id: payload}."""
    targets = route_ids or configured_route_ids()
    if len(targets) == 1:
        only_route = targets[0]
        return {only_route: fetch_trips_for_route(api_key, only_route)}

    results: dict[str, dict] = {}
    errors: dict[str, Exception] = {}

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(targets))) as pool:
        future_to_route = {
            pool.submit(fetch_trips_for_route, api_key, r_id): r_id for r_id in targets
        }
        for future in concurrent.futures.as_completed(future_to_route):
            r_id = future_to_route[future]
            try:
                results[r_id] = future.result()
            except Exception as exc:
                errors[r_id] = exc
                print(
                    f"collect_arrivals route_fetch_warning route_id={r_id} error={type(exc).__name__}",
                    flush=True,
                )

    if not results and errors:
        first_err = next(iter(errors.values()))
        raise first_err

    return results


def _iso_from_ms(ms: int | float | None) -> str | None:
    if not ms:
        return None
    return datetime.fromtimestamp(ms / 1000, tz=timezone.utc).isoformat()


def build_bronze_envelope(
    route_id: str,
    payload: dict,
    gcs_uri: str,
    ingested_at_dt: datetime | None = None,
) -> dict:
    """Wrap raw OneBusAway JSON into an immutable Bronze ELT record."""
    now_utc = ingested_at_dt or datetime.now(timezone.utc)
    poll_minute_epoch = int(now_utc.timestamp()) // 60 * 60
    oba_ms = payload.get("currentTime") or int(now_utc.timestamp() * 1000)
    oba_dt = datetime.fromtimestamp(oba_ms / 1000, tz=timezone.utc)
    service_date_pt = oba_dt.astimezone(PACIFIC).date().isoformat()

    data = payload.get("data") or {}
    trips_list = data.get("list") or []
    refs = data.get("references") or {}
    situations = refs.get("situations") or []

    return {
        "batch_id": compute_batch_id(poll_minute_epoch, route_id),
        "ingested_at": now_utc.isoformat(),
        "oba_current_time": oba_dt.isoformat(),
        "service_date_pt": service_date_pt,
        "queried_route_id": route_id,
        "gcs_uri": gcs_uri,
        "trip_count": len(trips_list),
        "situation_count": len(situations),
        # BigQuery NEWLINE_DELIMITED_JSON load maps JSON objects or JSON-formatted strings into JSON columns.
        "raw_payload": payload,
    }


def parse_observations(payload: dict, observed_at_ms: int | None = None) -> list[dict]:
    """Turn a trips-for-route response into normalized observation rows (one per active, predicted trip)."""
    data = payload.get("data") or {}
    refs = data.get("references") or {}
    trips = {t["id"]: t for t in refs.get("trips", []) if "id" in t}
    stops = {s["id"]: s for s in refs.get("stops", []) if "id" in s}
    routes = {r["id"]: r for r in refs.get("routes", []) if "id" in r}
    observed_at_ms = observed_at_ms or payload.get("currentTime") or int(time.time() * 1000)

    rows = []
    for entry in data.get("list", []):
        status = entry.get("status") or {}
        trip_id = entry.get("tripId")
        stop_id = status.get("nextStop")
        if not status.get("predicted") or not trip_id or not stop_id:
            continue
        if status.get("activeTripId") and status["activeTripId"] != trip_id:
            continue

        service_date_ms = status.get("serviceDate") or entry.get("serviceDate")
        if not service_date_ms:
            continue

        trip = trips.get(trip_id, {})
        route = routes.get(trip.get("routeId"), {})
        deviation = status.get("scheduleDeviation")
        stop_times = (entry.get("schedule") or {}).get("stopTimes") or []
        stop_time = next((st for st in stop_times if st.get("stopId") == stop_id), None)

        scheduled_ms = predicted_ms = None
        if stop_time and stop_time.get("arrivalTime") is not None:
            scheduled_ms = service_date_ms + stop_time["arrivalTime"] * 1000
            if deviation is not None:
                predicted_ms = scheduled_ms + deviation * 1000

        position = status.get("position") or {}
        rows.append({
            "service_date": datetime.fromtimestamp(service_date_ms / 1000, tz=PACIFIC).date().isoformat(),
            "observed_at": _iso_from_ms(observed_at_ms),
            "route_id": trip.get("routeId") or COLLECT_ROUTE_ID,
            "route_name": route.get("shortName") or None,
            "trip_id": trip_id,
            "direction_id": trip.get("directionId"),
            "headsign": trip.get("tripHeadsign"),
            "vehicle_id": status.get("vehicleId") or None,
            "stop_id": stop_id,
            "stop_name": stops.get(stop_id, {}).get("name"),
            "scheduled_arrival": _iso_from_ms(scheduled_ms),
            "predicted_arrival": _iso_from_ms(predicted_ms),
            "schedule_deviation_seconds": deviation,
            "next_stop_offset_seconds": status.get("nextStopTimeOffset"),
            "lat": position.get("lat"),
            "lon": position.get("lon"),
            "vehicle_updated_at": _iso_from_ms(status.get("lastUpdateTime")),
        })
    return rows


_infra_ready = False


def ensure_bronze_infrastructure(bq_client, storage_client) -> tuple[str, str]:
    """Ensure `us-west1` GCS Bronze bucket (with lifecycle rules) and BigQuery Bronze table exist."""
    global _infra_ready
    from google.api_core import exceptions as gcp_exceptions
    from google.cloud import bigquery

    project_id = bq_client.project
    bucket_name = bronze_bucket_name(project_id)
    dataset_ref = f"{project_id}.{DATASET_ID}"
    bronze_table_ref = f"{dataset_ref}.{BRONZE_RAW_TABLE_ID}"

    if _infra_ready:
        return bucket_name, bronze_table_ref

    # 1. Ensure GCS Bronze Bucket in us-west1 with Coldline/Expiration rules on oba_trips/ only.
    bucket = storage_client.bucket(bucket_name)
    try:
        bucket.reload()
    except gcp_exceptions.NotFound:
        bucket.storage_class = "STANDARD"
        bucket.iam_configuration.uniform_bucket_level_access_enabled = True
        bucket.add_lifecycle_set_storage_class_rule(
            "COLDLINE",
            age=GCS_COLDLINE_AGE_DAYS,
            matches_prefix=["oba_trips/"],
        )
        bucket.add_lifecycle_delete_rule(
            age=GCS_DELETE_AGE_DAYS,
            matches_prefix=["oba_trips/"],
        )
        storage_client.create_bucket(bucket, location=GCP_REGION)

    # 2. Ensure BigQuery Dataset in us-west1.
    dataset = bigquery.Dataset(dataset_ref)
    dataset.location = DATASET_LOCATION
    bq_client.create_dataset(dataset, exists_ok=True)

    # 3. Ensure Partitioned & Clustered Bronze Raw Batches Table.
    bronze_table = bigquery.Table(
        bronze_table_ref,
        schema=[
            bigquery.SchemaField(name, kind, mode=mode)
            for name, kind, mode in BRONZE_RAW_SCHEMA
        ],
    )
    bronze_table.time_partitioning = bigquery.TimePartitioning(
        type_=bigquery.TimePartitioningType.DAY,
        field="service_date_pt",
        expiration_ms=BRONZE_RETENTION_DAYS * 24 * 60 * 60 * 1000,
    )
    bronze_table.clustering_fields = ["queried_route_id", "batch_id"]
    bq_client.create_table(bronze_table, exists_ok=True)

    _infra_ready = True
    return bucket_name, bronze_table_ref


def serialize_ndjson_gzip(envelopes: list[dict]) -> bytes:
    """Serialize Bronze envelopes as gzipped NDJSON bytes."""
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", mtime=0) as gz:
        for env in envelopes:
            line = json.dumps(env, separators=(",", ":"), sort_keys=True) + "\n"
            gz.write(line.encode("utf-8"))
    return buf.getvalue()


def persist_bronze_batch(
    route_payloads: dict[str, dict],
    ingested_at_dt: datetime | None = None,
    bq_client=None,
    storage_client=None,
) -> dict:
    """Archive raw payloads to GCS Bronze and atomically load into BigQuery Bronze."""
    if not route_payloads:
        return {"batches": 0, "trips": 0, "gcs_uri": None}

    from google.cloud import bigquery, storage

    bq_client = bq_client or bigquery.Client(location=DATASET_LOCATION)
    storage_client = storage_client or storage.Client(project=bq_client.project)

    bucket_name, bronze_table_ref = ensure_bronze_infrastructure(bq_client, storage_client)
    now_utc = ingested_at_dt or datetime.now(timezone.utc)
    now_pt = now_utc.astimezone(PACIFIC)
    epoch_ms = int(now_utc.timestamp() * 1000)

    object_path = (
        f"oba_trips/dt={now_pt.strftime('%Y-%m-%d')}/"
        f"hr={now_pt.strftime('%H')}/"
        f"batch_{epoch_ms}.ndjson.gz"
    )
    gcs_uri = f"gs://{bucket_name}/{object_path}"

    envelopes = [
        build_bronze_envelope(
            route_id=route_id,
            payload=payload,
            gcs_uri=gcs_uri,
            ingested_at_dt=now_utc,
        )
        for route_id, payload in sorted(route_payloads.items())
    ]

    compressed_bytes = serialize_ndjson_gzip(envelopes)

    # Step 1 (Bronze Lake): Write immutable raw gzipped NDJSON object to GCS.
    bucket = storage_client.bucket(bucket_name)
    blob = bucket.blob(object_path)
    blob.content_type = "application/x-ndjson"
    blob.content_encoding = "gzip"
    blob.upload_from_string(compressed_bytes, content_type="application/x-ndjson")

    # Step 2 (Bronze Warehouse): Atomic BigQuery Load Job directly from the GCS URI.
    # BigQuery Load Jobs are 100% free and ACID-atomic (either the full batch commits or none).
    job_config = bigquery.LoadJobConfig(
        source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
        write_disposition=bigquery.WriteDisposition.WRITE_APPEND,
        schema=[
            bigquery.SchemaField(name, kind, mode=mode)
            for name, kind, mode in BRONZE_RAW_SCHEMA
        ],
    )
    load_job = bq_client.load_table_from_uri(
        gcs_uri,
        bronze_table_ref,
        location=DATASET_LOCATION,
        job_config=job_config,
    )
    load_job.result()  # Blocks until atomic commit completes.

    total_trips = sum(env["trip_count"] for env in envelopes)
    return {
        "batches": len(envelopes),
        "trips": total_trips,
        "gcs_uri": gcs_uri,
    }


def collect_once(api_key: str) -> int:
    """Poll configured Link routes and commit raw Bronze batch to GCS + BigQuery."""
    started = time.time()
    route_payloads = fetch_all_routes(api_key)
    summary = persist_bronze_batch(route_payloads)
    elapsed_ms = int((time.time() - started) * 1000)
    print(
        f"collect_arrivals success batches={summary['batches']} "
        f"trips={summary['trips']} gcs_uri={summary['gcs_uri']} elapsed_ms={elapsed_ms}",
        flush=True,
    )
    return summary["trips"]
