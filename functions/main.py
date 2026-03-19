import os
import requests
from firebase_functions import https_fn


@https_fn.on_request()
def get_arrivals(req: https_fn.Request) -> https_fn.Response:
    """Proxy OneBusAway arrivals API. Query param: stopId"""
    stop_id = req.args.get("stopId")
    if not stop_id:
        return https_fn.Response(
            '{"error": "stopId required"}',
            status=400,
            headers={"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"},
        )

    api_key = os.environ.get("OBA_API_KEY", "")
    if not api_key:
        return https_fn.Response(
            '{"error": "API key not configured"}',
            status=500,
            headers={"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"},
        )

    url = (
        f"https://api.pugetsound.onebusaway.org/api/where/"
        f"arrivals-and-departures-for-stop/{stop_id}.json?key={api_key}"
    )

    try:
        resp = requests.get(url, timeout=10)
        resp.raise_for_status()
        return https_fn.Response(
            resp.text,
            status=200,
            headers={"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"},
        )
    except requests.RequestException as e:
        return https_fn.Response(
            f'{{"error": "OneBusAway request failed: {str(e)}"}}',
            status=502,
            headers={"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"},
        )
