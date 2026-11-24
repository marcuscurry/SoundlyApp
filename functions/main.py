import os
import time
import requests
from firebase_functions import https_fn, options, scheduler_fn
from firebase_functions.params import SecretParam

# Run all functions in Oregon (us-west1), close to Puget Sound riders and OneBusAway.
options.set_global_options(region=options.SupportedRegion.US_WEST1)

# Stored in Secret Manager (`firebase functions:secrets:set OBA_API_KEY`) and
# exposed to bound functions as the OBA_API_KEY environment variable.
OBA_API_KEY = SecretParam("OBA_API_KEY")


CACHE_TTL_SECONDS = 20
REQUEST_TIMEOUT_SECONDS = 8
DEFAULT_MINUTES_BEFORE = 0
DEFAULT_MINUTES_AFTER = 60
MAX_MINUTES_AFTER = 120
_CACHE = {}


def _json_response(body: str, status: int) -> https_fn.Response:
    return https_fn.Response(
        body,
        status=status,
        headers={
            "Content-Type": "application/json",
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "public, max-age=15",
        },
    )


def _int_arg(req: https_fn.Request, name: str, default: int, minimum: int, maximum: int) -> int:
    raw_value = req.args.get(name)
    if raw_value is None:
        return default

    try:
        value = int(raw_value)
    except ValueError:
        return default

    return min(max(value, minimum), maximum)


@https_fn.on_request(secrets=[OBA_API_KEY], invoker="public")
def get_arrivals(req: https_fn.Request) -> https_fn.Response:
    """Proxy OneBusAway arrivals API. Query param: stopId"""
    stop_id = req.args.get("stopId")
    if not stop_id:
        return _json_response('{"error": "stopId required"}', 400)

    api_key = os.environ.get("OBA_API_KEY", "")
    if not api_key:
        print("get_arrivals configuration_error missing_oba_key")
        return _json_response('{"error": "Live arrivals are temporarily unavailable"}', 503)

    minutes_before = _int_arg(req, "minutesBefore", DEFAULT_MINUTES_BEFORE, 0, 30)
    minutes_after = _int_arg(req, "minutesAfter", DEFAULT_MINUTES_AFTER, 1, MAX_MINUTES_AFTER)
    cache_key = (stop_id, minutes_before, minutes_after)
    cached = _CACHE.get(cache_key)
    now = time.time()

    if cached and now - cached["created_at"] < CACHE_TTL_SECONDS:
        print(f"get_arrivals cache_hit stop_id={stop_id}")
        return _json_response(cached["body"], 200)

    url = (
        f"https://api.pugetsound.onebusaway.org/api/where/"
        f"arrivals-and-departures-for-stop/{stop_id}.json"
    )

    try:
        started_at = time.time()
        resp = requests.get(
            url,
            params={
                "key": api_key,
                "minutesBefore": minutes_before,
                "minutesAfter": minutes_after,
            },
            timeout=REQUEST_TIMEOUT_SECONDS,
        )
        resp.raise_for_status()
        elapsed_ms = int((time.time() - started_at) * 1000)
        print(f"get_arrivals success stop_id={stop_id} elapsed_ms={elapsed_ms}")
        _CACHE[cache_key] = {"created_at": now, "body": resp.text}
        return _json_response(resp.text, 200)
    except requests.RequestException as e:
        print(f"get_arrivals upstream_error stop_id={stop_id} error={type(e).__name__}")
        return _json_response('{"error": "Live arrivals are temporarily unavailable"}', 502)


# Every minute during Link service hours (Pacific); skips ~2-4 AM when trains aren't running.
# Only collects when COLLECT_ENABLED=true (set in functions/.env.prod), so dev doesn't duplicate data.
@scheduler_fn.on_schedule(
    schedule="* 0-1,4-23 * * *",
    timezone=scheduler_fn.Timezone("America/Los_Angeles"),
    secrets=[OBA_API_KEY],
)
def collect_arrivals(event) -> None:
    """Store one snapshot of active Link trips in BigQuery for later analysis."""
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
        print(f"collect_arrivals error={type(e).__name__} detail={e}", flush=True)
        raise
