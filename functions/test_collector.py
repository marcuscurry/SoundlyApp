import gzip
import json
import sys
import types
import unittest
from datetime import datetime, timezone
from unittest.mock import MagicMock, patch

try:
    import requests  # noqa: F401
except ImportError:
    sys.modules["requests"] = types.SimpleNamespace(get=None, RequestException=Exception)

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
            "situations": [{"id": "40_alert_1", "severity": "warning"}],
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
        self.assertEqual(row["scheduled_arrival"], "2026-11-22T22:07:30+00:00")
        self.assertEqual(row["predicted_arrival"], "2026-11-22T22:06:43+00:00")
        self.assertEqual(row["observed_at"], "2026-11-22T23:18:22.603000+00:00")

    def test_rows_match_schema_columns(self):
        row = collector.parse_observations(PAYLOAD)[0]
        self.assertEqual(set(row), {name for name, _, _ in collector.SCHEMA})

    def test_empty_payload(self):
        self.assertEqual(collector.parse_observations({"data": {"list": [], "references": {}}}), [])


class BronzeIngestionTests(unittest.TestCase):
    def setUp(self):
        collector._infra_ready = False

    def test_default_polls_both_1_line_and_2_line(self):
        with patch.dict(collector.os.environ, {}, clear=True):
            self.assertEqual(collector.configured_route_ids(), ["40_100479", "40_2LINE"])

    def test_deterministic_batch_id_is_idempotent_within_same_minute(self):
        b1 = collector.compute_batch_id(1795389480, "40_100479")
        b2 = collector.compute_batch_id(1795389480, "40_100479")
        b3 = collector.compute_batch_id(1795389480, "40_2LINE")
        self.assertEqual(b1, b2)
        self.assertNotEqual(b1, b3)

    def test_persist_bronze_batch_writes_gzipped_ndjson_and_runs_atomic_bq_load(self):
        fake_bq = MagicMock()
        fake_bq.project = "soundly-prod-515523"
        fake_storage = MagicMock()
        fake_bucket = MagicMock()
        fake_blob = MagicMock()
        fake_storage.bucket.return_value = fake_bucket
        fake_bucket.blob.return_value = fake_blob

        ingested_dt = datetime(2026, 11, 22, 23, 18, 25, tzinfo=timezone.utc)
        collector._infra_ready = True
        summary = collector.persist_bronze_batch(
            {"40_100479": PAYLOAD, "40_2LINE": PAYLOAD},
            ingested_at_dt=ingested_dt,
            bq_client=fake_bq,
            storage_client=fake_storage,
        )

        self.assertEqual(summary["batches"], 2)
        self.assertEqual(summary["trips"], 6)
        self.assertTrue(
            summary["gcs_uri"].startswith(
                "gs://soundly-prod-515523-transit-bronze/oba_trips/dt=2026-11-22/hr=15/"
            )
        )

        # Verify GCS received valid gzipped NDJSON containing unmodified raw_payload & situations.
        uploaded_bytes = fake_blob.upload_from_string.call_args.args[0]
        lines = gzip.decompress(uploaded_bytes).decode("utf-8").strip().splitlines()
        self.assertEqual(len(lines), 2)
        first_record = json.loads(lines[0])
        self.assertEqual(first_record["situation_count"], 1)
        self.assertEqual(first_record["raw_payload"]["currentTime"], 1795389502603)

        # Verify atomic BigQuery load job waited on `.result()`.
        fake_bq.load_table_from_uri.assert_called_once()
        fake_bq.load_table_from_uri.return_value.result.assert_called_once()


if __name__ == "__main__":
    unittest.main()
