import os
import requests
from firebase_functions import https_fn, options, scheduler_fn
from firebase_functions.params import SecretParam

import arrivals_proxy

# Run all functions in Oregon (us-west1), colocated with Firestore, GCS Bronze, and BigQuery.
options.set_global_options(region=options.SupportedRegion.US_WEST1)

# Stored in Secret Manager (`firebase functions:secrets:set OBA_API_KEY`) and
# exposed to bound functions as the OBA_API_KEY environment variable.
OBA_API_KEY = SecretParam("OBA_API_KEY")

CACHE_TTL_SECONDS = arrivals_proxy.FRESH_TTL_SECONDS
REQUEST_TIMEOUT_SECONDS = 8
DEFAULT_MINUTES_BEFORE = arrivals_proxy.CANONICAL_MINUTES_BEFORE
DEFAULT_MINUTES_AFTER = arrivals_proxy.CANONICAL_SHORT_MINUTES_AFTER
MAX_MINUTES_AFTER = arrivals_proxy.CANONICAL_LONG_MINUTES_AFTER
_CACHE = {}


def _json_response(
    body: str,
    status: int,
    extra_headers: dict[str, str] | None = None,
) -> https_fn.Response:
    headers = {
        "Content-Type": "application/json",
        "Access-Control-Allow-Origin": "*",
        "Cache-Control": "public, max-age=5, stale-while-revalidate=30",
    }
    if extra_headers:
        headers.update(extra_headers)
    return https_fn.Response(body, status=status, headers=headers)


def _int_arg(req: https_fn.Request, name: str, default: int, minimum: int, maximum: int) -> int:
    raw_value = req.args.get(name)
    if raw_value is None:
        return default

    try:
        value = int(raw_value)
    except ValueError:
        return default

    return min(max(value, minimum), maximum)


@https_fn.on_request(
    secrets=[OBA_API_KEY],
    invoker="public",
    cpu=1,
    memory=options.MemoryOption.MB_512,
    max_instances=10,
    concurrency=40,
)
def get_arrivals(req: https_fn.Request) -> https_fn.Response:
    """AP bounded-staleness OneBusAway proxy with single-flight coalescing & L1/L2/L3 failover."""
    stop_id = (req.args.get("stopId") or "").strip()
    if not stop_id:
        return _json_response('{"error": "stopId required"}', 400)
    if not arrivals_proxy.is_valid_stop_id(stop_id):
        return _json_response('{"error": "Invalid stopId"}', 400)

    api_key = os.environ.get("OBA_API_KEY", "")
    if not api_key:
        print("get_arrivals configuration_error missing_oba_key", flush=True)
        return _json_response('{"error": "Live arrivals are temporarily unavailable"}', 503)

    raw_minutes_before = _int_arg(req, "minutesBefore", DEFAULT_MINUTES_BEFORE, 0, 30)
    raw_minutes_after = _int_arg(req, "minutesAfter", DEFAULT_MINUTES_AFTER, 1, 240)
    minutes_before, minutes_after = arrivals_proxy.canonicalize_window(
        raw_minutes_before,
        raw_minutes_after,
    )
    min_observed_at_ms = _int_arg(req, "minObservedAt", 0, 0, 9_999_999_999_999)

    body, status_code, extra_headers = arrivals_proxy.resolve_arrivals(
        stop_id=stop_id,
        minutes_before=minutes_before,
        minutes_after=minutes_after,
        min_observed_at_ms=min_observed_at_ms,
        api_key=api_key,
        l1_cache=_CACHE,
        requests_module=requests,
        request_timeout_sec=REQUEST_TIMEOUT_SECONDS,
    )
    return _json_response(body, status_code, extra_headers=extra_headers)


# Plane 2 (Bronze Realtime): Every minute during Link service hours (skips ~2-4 AM PT).
@scheduler_fn.on_schedule(
    schedule="* 0-1,4-23 * * *",
    timezone=scheduler_fn.Timezone("America/Los_Angeles"),
    secrets=[OBA_API_KEY],
    memory=options.MemoryOption.MB_512,
)
def collect_arrivals(event) -> None:
    """Archive raw 1 Line & 2 Line snapshots to GCS Bronze and load atomically to BigQuery."""
    if os.environ.get("COLLECT_ENABLED", "").lower() != "true":
        return

    api_key = os.environ.get("OBA_API_KEY", "")
    if not api_key:
        print("collect_arrivals configuration_error missing_oba_key", flush=True)
        return

    import collector

    try:
        collector.collect_once(api_key)
    except Exception as e:
        safe_detail = arrivals_proxy.redact_secrets(str(e), api_key)
        print(f"collect_arrivals error={type(e).__name__} detail={safe_detail}", flush=True)
        raise RuntimeError(f"collect_arrivals failed ({type(e).__name__})") from None


# Plane 2 (Static GTFS): Daily at 03:15 AM PT during Link overnight closure.
@scheduler_fn.on_schedule(
    schedule="15 3 * * *",
    timezone=scheduler_fn.Timezone("America/Los_Angeles"),
    memory=options.MemoryOption.MB_512,
    timeout_sec=300,
)
def sync_static_gtfs(event) -> None:
    """Check Sound Transit static GTFS .zip SHA-256 and atomically swap version if updated."""
    if os.environ.get("COLLECT_ENABLED", "").lower() != "true":
        return

    import gtfs_static

    try:
        gtfs_static.sync_static_gtfs_once()
    except Exception as e:
        print(f"sync_static_gtfs error={type(e).__name__} detail={e}", flush=True)
        raise


# Plane 2 (Silver ELT): Hourly at :05 past the hour in BigQuery ACID transaction.
@scheduler_fn.on_schedule(
    schedule="5 * * * *",
    timezone=scheduler_fn.Timezone("America/Los_Angeles"),
    timeout_sec=180,
)
def transform_silver_elt(event) -> None:
    """Incrementally transform Bronze JSON batches into validated Silver tables."""
    if os.environ.get("COLLECT_ENABLED", "").lower() != "true":
        return

    import elt_pipeline

    try:
        elt_pipeline.run_silver_elt(lookback_days=1)
    except Exception as e:
        print(f"transform_silver_elt error={type(e).__name__} detail={e}", flush=True)
        raise


# Plane 2 (Gold ELT + L3 Export): Nightly at 03:30 AM PT right after static GTFS sync.
@scheduler_fn.on_schedule(
    schedule="30 3 * * *",
    timezone=scheduler_fn.Timezone("America/Los_Angeles"),
    memory=options.MemoryOption.MB_512,
    timeout_sec=180,
)
def transform_gold_elt(event) -> None:
    """Rebuild Gold analytics marts and export 36h static GTFS schedule fallback to Firestore."""
    if os.environ.get("COLLECT_ENABLED", "").lower() != "true":
        return

    import elt_pipeline

    try:
        elt_pipeline.run_gold_elt_and_export_fallback()
    except Exception as e:
        print(f"transform_gold_elt error={type(e).__name__} detail={e}", flush=True)
        raise
