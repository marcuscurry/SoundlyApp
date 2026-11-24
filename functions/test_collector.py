import sys
import types
import unittest

sys.modules.setdefault("requests", types.SimpleNamespace(get=None, RequestException=Exception))

import collector

SERVICE_DATE_MS = 1795334400000  # 2026-11-22 00:00 America/Los_Angeles


def _entry(trip_id, next_stop, predicted=True, active_trip_id=None, deviation=-47):
    return {
        "tripId": trip_id,
        "serviceDate": SERVICE_DATE_MS,
        "status": {
            "activeTripId": active_trip_id or trip_id,
            "nextStop": next_stop,
            "nextStopTimeOffset": 40,
            "predicted": predicted,
            "scheduleDeviation": deviation,
            "serviceDate": SERVICE_DATE_MS,
            "vehicleId": "40_352",
            "position": {"lat": 47.78, "lon": -122.31},
            "lastUpdateTime": 1795389483000,
        },
        "schedule": {
            "stopTimes": [
                {"stopId": "40_A", "arrivalTime": 50730},
                {"stopId": "40_B", "arrivalTime": 50850},
            ]
        },
    }


PAYLOAD = {
    "currentTime": 1795389502603,
    "data": {
        "list": [
            _entry("trip-1", "40_B"),
            _entry("trip-2", "40_A", predicted=False),
            _entry("trip-3", "40_A", active_trip_id="other-trip"),
        ],
        "references": {
            "trips": [
                {"id": "trip-1", "routeId": "40_100479", "directionId": "1", "tripHeadsign": "Lynnwood City Center"},
                {"id": "trip-2", "routeId": "40_100479", "directionId": "0", "tripHeadsign": "Federal Way"},
                {"id": "trip-3", "routeId": "40_2LINE", "directionId": "0", "tripHeadsign": "Redmond"},
            ],
            "stops": [{"id": "40_B", "name": "Roosevelt"}],
            "routes": [{"id": "40_100479", "shortName": "1 Line"}],
        },
    },
}


class ParseObservationsTests(unittest.TestCase):
    def test_keeps_only_predicted_trips_on_their_active_trip(self):
        rows = collector.parse_observations(PAYLOAD)
        self.assertEqual([r["trip_id"] for r in rows], ["trip-1"])

    def test_row_fields(self):
        row = collector.parse_observations(PAYLOAD)[0]
        self.assertEqual(row["service_date"], "2026-11-22")
        self.assertEqual(row["route_name"], "1 Line")
        self.assertEqual(row["stop_id"], "40_B")
        self.assertEqual(row["stop_name"], "Roosevelt")
        self.assertEqual(row["headsign"], "Lynnwood City Center")
        self.assertEqual(row["schedule_deviation_seconds"], -47)
        # 50850s after service-date midnight = 14:07:30 Pacific = 22:07:30 UTC; 47s early.
        self.assertEqual(row["scheduled_arrival"], "2026-11-22T22:07:30+00:00")
        self.assertEqual(row["predicted_arrival"], "2026-11-22T22:06:43+00:00")
        self.assertEqual(row["observed_at"], "2026-11-22T23:18:22.603000+00:00")

    def test_rows_match_schema_columns(self):
        row = collector.parse_observations(PAYLOAD)[0]
        self.assertEqual(set(row), {name for name, _, _ in collector.SCHEMA})

    def test_empty_payload(self):
        self.assertEqual(collector.parse_observations({"data": {"list": [], "references": {}}}), [])


if __name__ == "__main__":
    unittest.main()
