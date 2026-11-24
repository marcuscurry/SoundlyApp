"""Collect Link light rail arrival observations into BigQuery.

One OneBusAway `trips-for-route` call returns every active trip on the line
(it also includes 2 Line trips that share 1 Line track). For each trip with a
realtime prediction we store one row for the stop the train is heading to next.
The last observation per (service_date, trip_id, stop_id) is the best estimate
of when the train actually reached that stop; the `stop_arrivals` view exposes it.
"""

import os
import time
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

import requests

OBA_BASE_URL = "https://api.pugetsound.onebusaway.org/api/where"
COLLECT_ROUTE_ID = os.environ.get("COLLECT_ROUTE_ID", "40_100479")  # 1 Line
REQUEST_TIMEOUT_SECONDS = 15
PACIFIC = ZoneInfo("America/Los_Angeles")

DATASET_ID = os.environ.get("BQ_DATASET", "soundly_transit")
DATASET_LOCATION = os.environ.get("BQ_LOCATION", "US")
TABLE_ID = "arrival_observations"
VIEW_ID = "stop_arrivals"
RETENTION_DAYS = 90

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


def fetch_trips_for_route(api_key: str, route_id: str = COLLECT_ROUTE_ID) -> dict:
    resp = requests.get(
        f"{OBA_BASE_URL}/trips-for-route/{route_id}.json",
        params={"key": api_key, "includeStatus": "true", "includeSchedule": "true"},
        timeout=REQUEST_TIMEOUT_SECONDS,
    )
    resp.raise_for_status()
    return resp.json()


def _iso_from_ms(ms) -> str | None:
    if not ms:
        return None
    return datetime.fromtimestamp(ms / 1000, tz=timezone.utc).isoformat()


def parse_observations(payload: dict, observed_at_ms: int | None = None) -> list[dict]:
    """Turn a trips-for-route response into BigQuery rows (one per active, predicted trip)."""
    data = payload.get("data") or {}
    refs = data.get("references") or {}
    trips = {t["id"]: t for t in refs.get("trips", [])}
    stops = {s["id"]: s for s in refs.get("stops", [])}
    routes = {r["id"]: r for r in refs.get("routes", [])}
    observed_at_ms = observed_at_ms or payload.get("currentTime") or int(time.time() * 1000)

    rows = []
    for entry in data.get("list", []):
        status = entry.get("status") or {}
        trip_id = entry.get("tripId")
        stop_id = status.get("nextStop")
        # Skip trips without realtime data, or where the vehicle is on a different trip
        # than the schedule we were given.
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


_table_ready = False


def ensure_bigquery_objects(client) -> str:
    """Create the dataset, 90-day partitioned table, and dedup view if missing. Returns table ref."""
    global _table_ready
    from google.cloud import bigquery

    dataset_ref = f"{client.project}.{DATASET_ID}"
    table_ref = f"{dataset_ref}.{TABLE_ID}"
    if _table_ready:
        return table_ref

    dataset = bigquery.Dataset(dataset_ref)
    dataset.location = DATASET_LOCATION
    client.create_dataset(dataset, exists_ok=True)

    table = bigquery.Table(
        table_ref,
        schema=[bigquery.SchemaField(name, kind, mode=mode) for name, kind, mode in SCHEMA],
    )
    table.time_partitioning = bigquery.TimePartitioning(
        type_=bigquery.TimePartitioningType.DAY,
        field="service_date",
        expiration_ms=RETENTION_DAYS * 24 * 60 * 60 * 1000,
    )
    table.clustering_fields = ["route_id", "stop_id"]
    client.create_table(table, exists_ok=True)

    view = bigquery.Table(f"{dataset_ref}.{VIEW_ID}")
    view.view_query = f"""
        SELECT * EXCEPT(rn) FROM (
          SELECT *, ROW_NUMBER() OVER (
            PARTITION BY service_date, trip_id, stop_id ORDER BY observed_at DESC
          ) AS rn
          FROM `{table_ref}`
        )
        WHERE rn = 1
    """
    client.create_table(view, exists_ok=True)

    _table_ready = True
    return table_ref


def write_rows(rows: list[dict]) -> None:
    if not rows:
        return
    from google.cloud import bigquery

    client = bigquery.Client()
    table_ref = ensure_bigquery_objects(client)
    errors = client.insert_rows_json(table_ref, rows)
    if errors:
        raise RuntimeError(f"BigQuery insert errors: {errors[:3]}")


def collect_once(api_key: str) -> int:
    started = time.time()
    payload = fetch_trips_for_route(api_key)
    rows = parse_observations(payload)
    write_rows(rows)
    print(
        f"collect_arrivals success rows={len(rows)} elapsed_ms={int((time.time() - started) * 1000)}",
        flush=True,
    )
    return len(rows)
