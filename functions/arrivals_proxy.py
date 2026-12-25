"""AP Bounded-Staleness Live Arrivals Engine (`us-west1`).

Guarantees Availability + Partition Tolerance (AP) and Concurrency safety:
1. L1 Container RAM Cache (`FRESH_TTL_SECONDS = 6s` — preserves 5s/10s Soundly Pro Turbo Refresh).
2. Per-Key Single-Flight Coalescing (`threading.Lock` per `(stopId, before, after)`):
   If 40 commuters at Westlake hit an expired cache simultaneously, 1 thread calls OneBusAway
   while 39 await the shared result in memory—zero upstream stampedes.
3. L2 Shared Firestore Snapshot (`transit_cache/{doc_id}`):
   - Monotonic write guard (`incoming.observed_at_ms >= existing.observed_at_ms`) prevents
     countdowns from jumping backward across containers.
   - Stale-While-Revalidate failover (`STALE_FALLBACK_MAX_SECONDS = 180s`): if OneBusAway
     times out or returns 5xx/429, serves last-known-good L1/L2 payload instead of 502.
4. L3 Pre-compiled Static GTFS Schedule Fallback (`schedule_fallback/{stopId}`):
   - If OneBusAway has been dark > 180s, synthesizes a 100% schema-compatible
     `OneBusAwayResponse` JSON envelope (`predictedArrivalTime: 0`, `status: "scheduled"`)
     so `TransitAPI.swift` and `TransitWidget` degrade gracefully to static schedules.
"""

from __future__ import annotations

import gzip
import hashlib
import json
import os
import re
import threading
import time
import urllib.parse
from datetime import datetime, timedelta, timezone

FRESH_TTL_SECONDS = 6
L2_FRESH_TTL_SECONDS = 8
L2_WRITE_MIN_INTERVAL_SECONDS = 30
STALE_FALLBACK_MAX_SECONDS = 180
L3_FALLBACK_MAX_AGE_SECONDS = 36 * 3600

SOUNDLY_USER_AGENT = "SoundlyTransit/1.0 (+https://www.rozar.net/soundly; support@rozar.net)"

CANONICAL_MINUTES_BEFORE = 2
CANONICAL_SHORT_MINUTES_AFTER = 60
CANONICAL_LONG_MINUTES_AFTER = 120

# Strict allowlist for Soundly's 72 Sound Transit 1 Line & 2 Line platform stop IDs.
# Blocks `../` path traversal, non-Link bus stop scraping, and cache-busting attacks against OBA_API_KEY.
STOP_ID_PATTERN = re.compile(r"^[0-9]{1,4}_[A-Za-z0-9_-]{1,32}$")
_URL_KEY_PARAM_RE = re.compile(r"([?&]key=)[^&\s\"']+", re.IGNORECASE)
_ALLOWED_LINK_STOP_IDS: frozenset[str] | None = None


def allowed_link_stop_ids() -> frozenset[str]:
    global _ALLOWED_LINK_STOP_IDS
    if _ALLOWED_LINK_STOP_IDS is None:
        import eta_model

        _ALLOWED_LINK_STOP_IDS = frozenset(eta_model.STOP_METADATA.keys())
    return _ALLOWED_LINK_STOP_IDS


def is_valid_stop_id(stop_id: str | None) -> bool:
    if not isinstance(stop_id, str):
        return False
    if STOP_ID_PATTERN.fullmatch(stop_id) is None:
        return False
    return stop_id in allowed_link_stop_ids()


def canonicalize_window(minutes_before: int, minutes_after: int) -> tuple[int, int]:
    """Snap query horizon params into 2 canonical cache buckets per stop (`(2, 60)` or `(2, 120)`).

    Prevents cache-key fragmentation from dynamic client countdown horizons (e.g. 67m, 66m, 73m)
    and blocks external query-param cache-busting attacks against the upstream OneBusAway API key.
    """
    snapped_after = (
        CANONICAL_SHORT_MINUTES_AFTER
        if minutes_after <= CANONICAL_SHORT_MINUTES_AFTER
        else CANONICAL_LONG_MINUTES_AFTER
    )
    return (CANONICAL_MINUTES_BEFORE, snapped_after)


def redact_secrets(text: str, secret: str = "") -> str:
    sanitized = _URL_KEY_PARAM_RE.sub(r"\1[REDACTED]", text)
    if secret:
        sanitized = sanitized.replace(secret, "[REDACTED]")
    return sanitized

FIRESTORE_TRANSIT_CACHE_COLLECTION = "transit_cache"
FIRESTORE_FALLBACK_COLLECTION = "schedule_fallback"

_FLIGHT_MAP_LOCK = threading.Lock()
_KEY_LOCKS: dict[tuple[str, int, int], threading.Lock] = {}
_FS_CLIENT = None
_FS_CLIENT_LOCK = threading.Lock()


def _get_key_lock(cache_key: tuple[str, int, int]) -> threading.Lock:
    with _FLIGHT_MAP_LOCK:
        lock = _KEY_LOCKS.get(cache_key)
        if lock is None:
            if len(_KEY_LOCKS) > 512:
                # Prune only idle locks so held single-flight locks are never evicted mid-flight.
                for existing_key in list(_KEY_LOCKS.keys()):
                    existing_lock = _KEY_LOCKS.get(existing_key)
                    if existing_lock is not None and not existing_lock.locked():
                        _KEY_LOCKS.pop(existing_key, None)
            lock = threading.Lock()
            _KEY_LOCKS[cache_key] = lock
        return lock


def is_firestore_cache_enabled() -> bool:
    return os.environ.get("FIRESTORE_CACHE_ENABLED", "").lower() == "true"


def _get_firestore_client():
    global _FS_CLIENT
    if _FS_CLIENT is not None:
        return _FS_CLIENT
    with _FS_CLIENT_LOCK:
        if _FS_CLIENT is None:
            from google.cloud import firestore

            _FS_CLIENT = firestore.Client()
        return _FS_CLIENT


def _cache_doc_id(cache_key: tuple[str, int, int]) -> str:
    stop_id, minutes_before, minutes_after = cache_key
    raw = f"{stop_id}:{minutes_before}:{minutes_after}"
    # Firestore document IDs cannot contain '/'. Hash if unusual characters appear.
    safe_stop = "".join(ch if ch.isalnum() or ch in ("_", "-") else "_" for ch in stop_id)
    digest = hashlib.sha1(raw.encode("utf-8")).hexdigest()[:10]
    return f"{safe_stop}_{minutes_before}_{minutes_after}_{digest}"


def extract_observed_at_ms(body_text: str, fallback_ms: int) -> int:
    """Extract upstream `currentTime` (epoch ms) from OneBusAway JSON without mutating body."""
    try:
        parsed = json.loads(body_text)
        if isinstance(parsed, dict):
            ct = parsed.get("currentTime")
            if isinstance(ct, (int, float)) and ct > 0:
                return int(ct)
    except (ValueError, TypeError):
        pass
    return fallback_ms


def _store_l1(
    l1_cache: dict,
    cache_key: tuple[str, int, int],
    body: str,
    created_at: float,
    observed_at_ms: int,
    eta_model_version: str | None = None,
) -> dict:
    existing = l1_cache.get(cache_key)
    if existing and existing.get("observed_at_ms", 0) > observed_at_ms:
        # Monotonic guard: never overwrite a newer snapshot with an older upstream response.
        return existing

    entry = {
        "created_at": created_at,
        "observed_at_ms": observed_at_ms,
        "body": body,
        "l2_synced_at": existing.get("l2_synced_at", 0.0) if existing else 0.0,
        "l2_observed_ms": existing.get("l2_observed_ms", 0) if existing else 0,
    }
    if eta_model_version:
        entry["eta_model_version"] = eta_model_version
    l1_cache[cache_key] = entry
    return entry


def read_l2_cache(cache_key: tuple[str, int, int], fs_client=None) -> dict | None:
    """Fail-open read from Firestore `transit_cache/{doc_id}`."""
    if fs_client is None and not is_firestore_cache_enabled():
        return None
    try:
        client = fs_client or _get_firestore_client()
        snap = (
            client.collection(FIRESTORE_TRANSIT_CACHE_COLLECTION)
            .document(_cache_doc_id(cache_key))
            .get()
        )
        if not snap.exists:
            return None
        data = snap.to_dict() or {}
        payload_gz = data.get("payload_gzip")
        if not payload_gz:
            return None
        body = gzip.decompress(payload_gz).decode("utf-8")
        fetched_at_ms = int(data.get("fetched_at_ms") or 0)
        observed_at_ms = int(data.get("observed_at_ms") or fetched_at_ms)
        return {
            "created_at": fetched_at_ms / 1000.0,
            "observed_at_ms": observed_at_ms,
            "body": body,
        }
    except Exception as exc:
        print(f"get_arrivals l2_read_skip error={type(exc).__name__}", flush=True)
        return None


def write_l2_cache_monotonic(
    cache_key: tuple[str, int, int],
    body: str,
    fetched_at: float,
    observed_at_ms: int,
    fs_client=None,
    known_l2_observed_ms: int = 0,
) -> bool:
    """Fail-open monotonic write to Firestore `transit_cache/{doc_id}`."""
    if fs_client is None and not is_firestore_cache_enabled():
        return False
    try:
        client = fs_client or _get_firestore_client()
        doc_ref = client.collection(FIRESTORE_TRANSIT_CACHE_COLLECTION).document(
            _cache_doc_id(cache_key)
        )
        if known_l2_observed_ms > 0:
            if known_l2_observed_ms > observed_at_ms:
                return False
        else:
            existing_snap = doc_ref.get()
            if existing_snap.exists:
                existing_obs = int((existing_snap.to_dict() or {}).get("observed_at_ms") or 0)
                if existing_obs > observed_at_ms:
                    return False

        compressed = gzip.compress(body.encode("utf-8"), compresslevel=6)
        ttl_expires_at = datetime.fromtimestamp(fetched_at, tz=timezone.utc) + timedelta(hours=24)
        doc_ref.set(
            {
                "stop_id": cache_key[0],
                "minutes_before": cache_key[1],
                "minutes_after": cache_key[2],
                "fetched_at_ms": int(fetched_at * 1000),
                "observed_at_ms": observed_at_ms,
                "ttl_expires_at": ttl_expires_at,
                "payload_gzip": compressed,
            }
        )
        return True
    except Exception as exc:
        print(f"get_arrivals l2_write_skip error={type(exc).__name__}", flush=True)
        return False


def synthesize_l3_static_fallback(
    stop_id: str,
    minutes_before: int,
    minutes_after: int,
    now_epoch: float,
    fs_client=None,
) -> str | None:
    """Build an OBA-compatible JSON response from pre-compiled static GTFS stop-times."""
    if fs_client is None and not is_firestore_cache_enabled():
        return None
    try:
        client = fs_client or _get_firestore_client()
        snap = client.collection(FIRESTORE_FALLBACK_COLLECTION).document(stop_id).get()
        if not snap.exists:
            return None
        doc = snap.to_dict() or {}
        now_ms = int(now_epoch * 1000)
        generated_at_ms = int(doc.get("generated_at_ms") or 0)
        if generated_at_ms <= 0 or (now_ms - generated_at_ms) > (L3_FALLBACK_MAX_AGE_SECONDS * 1000):
            print(
                f"get_arrivals l3_fallback_stale stop_id={stop_id} generated_at_ms={generated_at_ms}",
                flush=True,
            )
            return None
        departures = doc.get("departures") or []
        window_start_ms = now_ms - (minutes_before * 60 * 1000)
        window_end_ms = now_ms + (minutes_after * 60 * 1000)

        arrivals_and_departures = []
        for dep in departures:
            sched_ms = int(dep.get("scheduledArrivalTime") or 0)
            if window_start_ms <= sched_ms <= window_end_ms:
                arrivals_and_departures.append(
                    {
                        "tripId": dep.get("tripId"),
                        "routeShortName": dep.get("routeShortName") or "Link",
                        "tripHeadsign": dep.get("tripHeadsign") or "",
                        "stopId": stop_id,
                        "vehicleId": None,
                        "numberOfStopsAway": None,
                        "scheduledArrivalTime": sched_ms,
                        "predictedArrivalTime": 0,
                        "status": "scheduled",
                        "tripStatus": None,
                    }
                )

        envelope = {
            "code": 200,
            "currentTime": now_ms,
            "text": "OK (Static GTFS Fallback)",
            "version": 2,
            "data": {
                "entry": {
                    "stopId": stop_id,
                    "arrivalsAndDepartures": arrivals_and_departures,
                },
                "references": {
                    "situations": [],
                },
            },
        }
        return json.dumps(envelope, separators=(",", ":"))
    except Exception as exc:
        print(f"get_arrivals l3_fallback_skip stop_id={stop_id} error={type(exc).__name__}", flush=True)
        return None


def resolve_arrivals(
    *,
    stop_id: str,
    minutes_before: int,
    minutes_after: int,
    min_observed_at_ms: int,
    api_key: str,
    l1_cache: dict,
    requests_module,
    request_timeout_sec: int = 8,
    fs_client=None,
    now_fn=time.time,
) -> tuple[str, int, dict[str, str]]:
    """Execute the AP multi-tier resolution ladder and return `(body, status_code, extra_headers)`."""
    if not is_valid_stop_id(stop_id):
        return ('{"error": "Invalid stopId"}', 400, {})

    cache_key = (stop_id, minutes_before, minutes_after)
    now = now_fn()

    def _meets_monotonic(entry: dict | None) -> bool:
        if not entry:
            return False
        if min_observed_at_ms > 0 and entry.get("observed_at_ms", 0) < min_observed_at_ms:
            return False
        return True

    def _headers(
        source: str,
        observed_ms: int,
        created_at: float,
        eta_model_version: str | None = None,
    ) -> dict[str, str]:
        staleness = max(0, int(now - created_at))
        hdrs = {
            "X-Soundly-Source": source,
            "X-Soundly-Observed-At": str(observed_ms),
            "X-Soundly-Staleness-Sec": str(staleness),
        }
        if eta_model_version:
            hdrs["X-Soundly-ETA-Model"] = eta_model_version
        return hdrs

    # Fast path 1: Lock-free L1 container RAM hit.
    cached_l1 = l1_cache.get(cache_key)
    if (
        cached_l1
        and (now - cached_l1["created_at"] < FRESH_TTL_SECONDS)
        and _meets_monotonic(cached_l1)
    ):
        print(f"get_arrivals l1_cache_hit stop_id={stop_id}", flush=True)
        return (
            cached_l1["body"],
            200,
            _headers(
                "L1_FRESH",
                cached_l1.get("observed_at_ms", int(now * 1000)),
                cached_l1["created_at"],
                cached_l1.get("eta_model_version"),
            ),
        )

    # Single-Flight Coalescing Lock per `(stop_id, minutes_before, minutes_after)`.
    deferred_shadow_flush = None
    live_result: tuple[str, int, dict[str, str]] | None = None
    key_lock = _get_key_lock(cache_key)
    with key_lock:
        now = now_fn()
        # Re-check L1 in case an earlier flight populated it while we waited on `key_lock`.
        cached_l1 = l1_cache.get(cache_key)
        if (
            cached_l1
            and (now - cached_l1["created_at"] < FRESH_TTL_SECONDS)
            and _meets_monotonic(cached_l1)
        ):
            print(f"get_arrivals single_flight_coalesced stop_id={stop_id}", flush=True)
            return (
                cached_l1["body"],
                200,
                _headers(
                    "L1_FRESH",
                    cached_l1.get("observed_at_ms", int(now * 1000)),
                    cached_l1["created_at"],
                    cached_l1.get("eta_model_version"),
                ),
            )

        # Tier 2: Check shared Firestore L2 cache only when L1 is cold or older than L2's fresh window
        # (avoids redundant Firestore reads every 6s on an already-warm container).
        cached_l2 = None
        if cached_l1 is None or (now - cached_l1["created_at"] >= L2_FRESH_TTL_SECONDS):
            cached_l2 = read_l2_cache(cache_key, fs_client=fs_client)
            if cached_l2:
                cached_l1 = _store_l1(
                    l1_cache,
                    cache_key,
                    cached_l2["body"],
                    cached_l2["created_at"],
                    cached_l2["observed_at_ms"],
                )
                cached_l1["l2_synced_at"] = cached_l2["created_at"]
                cached_l1["l2_observed_ms"] = cached_l2["observed_at_ms"]
                if (now - cached_l2["created_at"] < L2_FRESH_TTL_SECONDS) and _meets_monotonic(cached_l2):
                    print(f"get_arrivals l2_cache_hit stop_id={stop_id}", flush=True)
                    return (
                        cached_l2["body"],
                        200,
                        _headers("L2_FRESH", cached_l2["observed_at_ms"], cached_l2["created_at"]),
                    )

        # Tier 3a: Fetch live from OneBusAway.
        encoded_stop_id = urllib.parse.quote(stop_id, safe="")
        url = (
            f"https://api.pugetsound.onebusaway.org/api/where/"
            f"arrivals-and-departures-for-stop/{encoded_stop_id}.json"
        )
        try:
            started_at = now_fn()
            resp = requests_module.get(
                url,
                params={
                    "key": api_key,
                    "minutesBefore": minutes_before,
                    "minutesAfter": minutes_after,
                },
                headers={"User-Agent": SOUNDLY_USER_AGENT},
                timeout=request_timeout_sec,
            )
            resp.raise_for_status()
            fetched_at = now_fn()
            elapsed_ms = int((fetched_at - started_at) * 1000)
            observed_ms = extract_observed_at_ms(resp.text, int(fetched_at * 1000))

            served_body = resp.text
            applied_eta_model: str | None = None
            if (
                os.environ.get("ETA_LIVE_SERVING_ENABLED", "").lower() == "true"
                or os.environ.get("ETA_SHADOW_ENABLED", "").lower() == "true"
            ):
                try:
                    import eta_shadow

                    served_body, applied_eta_model, _, deferred_rows = (
                        eta_shadow.process_oba_stop_response_deferred(
                            resp.text,
                            stop_id=stop_id,
                            fs_client=fs_client,
                            now_fn=now_fn,
                        )
                    )
                    if deferred_rows:
                        deferred_shadow_flush = (eta_shadow, deferred_rows)
                except Exception as shadow_exc:
                    print(
                        f"get_arrivals eta_hook_skip stop_id={stop_id} error={type(shadow_exc).__name__}",
                        flush=True,
                    )

            winner = _store_l1(
                l1_cache,
                cache_key,
                served_body,
                fetched_at,
                observed_ms,
                eta_model_version=applied_eta_model,
            )
            last_l2_sync = winner.get("l2_synced_at", 0.0)
            if (last_l2_sync <= 0.0) or (winner["created_at"] - last_l2_sync >= L2_WRITE_MIN_INTERVAL_SECONDS):
                wrote_l2 = write_l2_cache_monotonic(
                    cache_key,
                    winner["body"],
                    winner["created_at"],
                    winner["observed_at_ms"],
                    fs_client=fs_client,
                    known_l2_observed_ms=winner.get("l2_observed_ms", 0),
                )
                if wrote_l2:
                    winner["l2_synced_at"] = winner["created_at"]
                    winner["l2_observed_ms"] = winner["observed_at_ms"]
            print(f"get_arrivals success stop_id={stop_id} elapsed_ms={elapsed_ms}", flush=True)
            live_result = (
                winner["body"],
                200,
                _headers(
                    "UPSTREAM_LIVE",
                    winner["observed_at_ms"],
                    winner["created_at"],
                    winner.get("eta_model_version"),
                ),
            )
        except requests_module.RequestException as exc:
            print(
                f"get_arrivals upstream_error stop_id={stop_id} error={type(exc).__name__}",
                flush=True,
            )

        if live_result is None:
            # Tier 3b (AP Partition Tolerance): Serve Stale-While-Revalidate L1/L2 up to 180s old!
            if cached_l1 is None and cached_l2 is None:
                cached_l2 = read_l2_cache(cache_key, fs_client=fs_client)
            best_stale = cached_l1 or cached_l2
            if best_stale and (now - best_stale["created_at"] <= STALE_FALLBACK_MAX_SECONDS):
                print(f"get_arrivals stale_fallback_hit stop_id={stop_id}", flush=True)
                return (
                    best_stale["body"],
                    200,
                    _headers(
                        "L2_STALE_FALLBACK",
                        best_stale.get("observed_at_ms", int(best_stale["created_at"] * 1000)),
                        best_stale["created_at"],
                    ),
                )

            # Tier 3c (Deep Outage AP Failover): Synthesize static GTFS scheduled arrivals!
            static_body = synthesize_l3_static_fallback(
                stop_id=stop_id,
                minutes_before=minutes_before,
                minutes_after=minutes_after,
                now_epoch=now,
                fs_client=fs_client,
            )
            if static_body is not None:
                print(f"get_arrivals l3_static_gtfs_hit stop_id={stop_id}", flush=True)
                return (
                    static_body,
                    200,
                    _headers("L3_STATIC_GTFS", int(now * 1000), now),
                )

            return (
                '{"error": "Live arrivals are temporarily unavailable"}',
                502,
                {"X-Soundly-Source": "UPSTREAM_UNAVAILABLE"},
            )

    # Flush shadow BigQuery rows outside `key_lock` so coalesced requests return immediately from L1.
    if deferred_shadow_flush is not None:
        shadow_mod, rows_to_flush = deferred_shadow_flush
        try:
            shadow_mod.flush_shadow_predictions(rows_to_flush)
        except Exception as flush_exc:
            print(
                f"get_arrivals eta_flush_skip stop_id={stop_id} error={type(flush_exc).__name__}",
                flush=True,
            )

    return live_result
