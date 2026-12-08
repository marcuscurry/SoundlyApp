#!/usr/bin/env python3
"""
Fetch Link Light Rail arrivals from the OneBusAway API.

Usage: python scripts/fetch_arrivals.py [stop_id]
Example: python scripts/fetch_arrivals.py 40_990003

Friendly aliases:
- roosevelt-south -> 40_990003
- roosevelt-north -> 40_990004
"""

import json
import os
import re
import sys
from datetime import datetime
from pathlib import Path
from urllib import error, parse, request

DEFAULT_STOP_ID = "40_990003"
TARGET_ROUTE = "1 Line"
PROJECT_ROOT = Path(__file__).resolve().parents[1]
ENV_PATH = PROJECT_ROOT / ".env"
STOP_ALIASES = {
    "roosevelt-south": "40_990003",
    "roosevelt-north": "40_990004",
}


def load_api_key() -> str:
    """Load the OneBusAway API key from the environment or local .env file."""
    for key_name in ("OBA_API_KEY", "ONEBUSAWAY_API_KEY"):
        value = os.getenv(key_name)
        if value:
            return value

    if ENV_PATH.exists():
        for raw_line in ENV_PATH.read_text().splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue

            key, value = line.split("=", 1)
            if key.strip() in {"OBA_API_KEY", "ONEBUSAWAY_API_KEY"}:
                api_key = value.strip().strip("'").strip('"')
                if api_key:
                    return api_key

    raise ValueError("Missing OneBusAway API key. Set OBA_API_KEY in .env or your shell.")


def get_stop_id_from_args() -> str:
    """Read the stop ID from the CLI, defaulting to the configured stop."""
    args = sys.argv[1:]
    if not args:
        return DEFAULT_STOP_ID

    if args[0] in {"-h", "--help"}:
        print(__doc__.strip())
        raise SystemExit(0)

    return resolve_stop_input(args[0])


def resolve_stop_input(stop_input: str) -> str:
    """Resolve a friendly alias to a stop ID, or return the raw stop ID."""
    normalized_input = stop_input.strip().lower()
    return STOP_ALIASES.get(normalized_input, stop_input.strip())


def build_url(stop_id: str, api_key: str) -> str:
    """Build the arrivals endpoint URL for the provided stop ID."""
    encoded_stop_id = parse.quote(stop_id, safe="")
    query = parse.urlencode(
        {
            "key": api_key,
            "minutesBefore": 0,
            "minutesAfter": 60,
        }
    )
    return (
        "https://api.pugetsound.onebusaway.org/api/where/"
        f"arrivals-and-departures-for-stop/{encoded_stop_id}.json?{query}"
    )


def fetch_raw_response(url: str) -> str:
    """Fetch the API response body as text."""
    req = request.Request(
        url,
        headers={
            "Accept": "application/json",
            "User-Agent": "SeattleTransitTracker/0.1",
        },
    )

    try:
        with request.urlopen(req, timeout=15) as response:
            return response.read().decode("utf-8")
    except error.HTTPError as exc:
        details = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"OneBusAway returned HTTP {exc.code}: {details}") from exc
    except error.URLError as exc:
        raise RuntimeError(f"Network error while contacting OneBusAway: {exc.reason}") from exc


def parse_response(raw_text: str) -> dict:
    """Parse and validate the JSON response payload."""
    try:
        payload = json.loads(raw_text)
    except json.JSONDecodeError as exc:
        raise ValueError("OneBusAway returned invalid JSON.") from exc

    if not isinstance(payload, dict):
        raise ValueError("Expected top-level JSON object from OneBusAway.")

    if payload.get("code") != 200:
        message = payload.get("text") or "Unknown API error"
        raise ValueError(f"OneBusAway error: {message}")

    data = payload.get("data")
    if not isinstance(data, dict):
        raise ValueError("Response missing `data` object.")

    entry = data.get("entry")
    if not isinstance(entry, dict):
        raise ValueError("Response missing `entry` object.")

    arrivals = entry.get("arrivalsAndDepartures")
    if not isinstance(arrivals, list):
        raise ValueError("Response missing `arrivalsAndDepartures` list.")

    return payload


def extract_arrivals(payload: dict) -> list[dict]:
    """Extract a simplified list of arrival records from the API payload."""
    arrivals = payload["data"]["entry"]["arrivalsAndDepartures"]
    simplified_arrivals: list[dict] = []

    for arrival in arrivals:
        route_name = arrival.get("routeShortName") or "Unknown"
        if route_name != TARGET_ROUTE:
            continue

        predicted_time = arrival.get("predictedArrivalTime") or 0
        scheduled_time = arrival.get("scheduledArrivalTime") or 0
        arrival_time = predicted_time or scheduled_time

        if not arrival_time:
            continue

        simplified_arrivals.append(
            {
                "route": route_name,
                "headsign": arrival.get("tripHeadsign") or "Unknown destination",
                "status": arrival.get("status") or "",
                "arrival_time_ms": arrival_time,
                "is_predicted": bool(predicted_time),
            }
        )

    simplified_arrivals.sort(key=lambda item: item["arrival_time_ms"])
    return simplified_arrivals


def format_arrivals(arrivals: list[dict]) -> str:
    """Format arrivals into simple human-readable output."""
    if not arrivals:
        return f"No upcoming {TARGET_ROUTE} trains found in the next hour."

    now = datetime.now().timestamp()
    lines = [f"Upcoming {TARGET_ROUTE} trains:"]

    for arrival in arrivals[:10]:
        arrival_seconds = arrival["arrival_time_ms"] / 1000
        minutes_away = max(0, round((arrival_seconds - now) / 60))
        clock_time = datetime.fromtimestamp(arrival_seconds).strftime("%I:%M %p").lstrip("0")
        realtime_label = "real-time" if arrival["is_predicted"] else "scheduled"
        status = f" ({arrival['status']})" if arrival["status"] else ""
        lines.append(
            f"- {arrival['route']} to {arrival['headsign']} in {minutes_away} min "
            f"at {clock_time} [{realtime_label}]{status}"
        )

    return "\n".join(lines)


def main() -> int:
    """Fetch and print upcoming arrivals for a stop."""
    try:
        stop_id = get_stop_id_from_args()
        api_key = load_api_key()
        url = build_url(stop_id, api_key)
        raw_text = fetch_raw_response(url)
        payload = parse_response(raw_text)
        arrivals = extract_arrivals(payload)
        output = format_arrivals(arrivals)
        print(f"Stop ID: {stop_id}")
        print(output)
        return 0
    except Exception as exc:
        safe_error = re.sub(r"([?&]key=)[^&\s\"']+", r"\1[REDACTED]", str(exc), flags=re.IGNORECASE)
        print(f"Error: {safe_error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
