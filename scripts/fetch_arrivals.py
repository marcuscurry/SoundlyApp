#!/usr/bin/env python3
"""
Fetch Link Light Rail arrivals from OneBusAway API.
Usage: python scripts/fetch_arrivals.py [stop_id]
Example: python scripts/fetch_arrivals.py 1_75403
"""

import json
import os
import sys
from pathlib import Path

# Load .env from project root (no extra deps required)
PROJECT_ROOT = Path(__file__).resolve().parent.parent
ENV_PATH = PROJECT_ROOT / ".env"
if ENV_PATH.exists():
    for line in ENV_PATH.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, _, val = line.partition("=")
            os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))

OBA_BASE = "https://api.pugetsound.onebusaway.org/api/where"
LINK_ROUTES = {"1", "2"}  # Link Line 1 & 2


def fetch_arrivals(stop_id: str, api_key: str) -> dict:
    url = f"{OBA_BASE}/arrivals-and-departures-for-stop/{stop_id}.json?key={api_key}"
    import urllib.request

    with urllib.request.urlopen(url, timeout=10) as resp:
        return json.loads(resp.read().decode())


def main():
    api_key = os.environ.get("OBA_API_KEY", "").strip()
    if not api_key:
        print("Error: OBA_API_KEY not set.", file=sys.stderr)
        print("Create a .env file with OBA_API_KEY=your_key (see .env.example)", file=sys.stderr)
        sys.exit(1)

    stop_id = sys.argv[1] if len(sys.argv) > 1 else "1_75403"  # Westlake default
    print(f"Fetching arrivals for stop {stop_id}...", file=sys.stderr)

    try:
        data = fetch_arrivals(stop_id, api_key)
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        sys.exit(1)

    if data.get("code") != 200:
        print(json.dumps(data, indent=2))
        sys.exit(1)

    arrivals = data.get("data", {}).get("entry", {}).get("arrivalsAndDepartures", [])
    link_arrivals = [a for a in arrivals if a.get("routeShortName") in LINK_ROUTES]

    print(json.dumps({"arrivals": link_arrivals, "raw": data}, indent=2))


if __name__ == "__main__":
    main()
