import json
import sys
import tempfile
import types
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

try:
    import requests  # noqa: F401
except ImportError:
    sys.modules["requests"] = types.SimpleNamespace(get=Mock(), RequestException=Exception)

import arrivals_proxy
import elt_pipeline
import eta_model
import eta_shadow

# Import realistic Link simulation helper from scripts/train_and_eval_eta_model.py
SCRIPTS_DIR = Path(__file__).resolve().parents[1] / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))
import train_and_eval_eta_model as train_cli  # noqa: E402


class EtaModelAndFeatureTests(unittest.TestCase):
    def test_station_resolution_and_corridor_zones_cover_1_and_2_lines(self):
        nb_sym, r1 = eta_model.resolve_stop_id_from_feedback(
            "Symphony Station", headsign="To Lynnwood City Center", line_label="1 Line"
        )
        sb_sym, _ = eta_model.resolve_stop_id_from_feedback(
            "Symphony Station", headsign="Federal Way Downtown", line_label="1 Line"
        )
        bellevue_sb, r2 = eta_model.resolve_stop_id_from_feedback(
            "Bellevue Downtown", headsign="Downtown Redmond", line_label="2 Line"
        )

        self.assertEqual(nb_sym, "40_565")
        self.assertEqual(sb_sym, "40_455")
        self.assertEqual(r1, "40_100479")
        self.assertEqual(bellevue_sb, "40_E15-T2")
        self.assertEqual(r2, "40_2LINE")

        self.assertEqual(eta_model.classify_corridor_zone("40_565"), eta_model.ZONE_DOWNTOWN_TUNNEL)
        self.assertEqual(eta_model.classify_corridor_zone("40_55656"), eta_model.ZONE_RAINIER_SURFACE)
        self.assertEqual(eta_model.classify_corridor_zone("40_N23-T1"), eta_model.ZONE_NORTH)
        self.assertEqual(eta_model.classify_corridor_zone("40_E15-T2"), eta_model.ZONE_EASTSIDE_2LINE)

    def test_feature_extractor_handles_missing_fields_and_empirical_bayes_prior(self):
        prior = eta_model.SegmentDriftPrior(shrinkage_m=10.0)
        prior.fit(
            [
                {
                    "route_id": "40_100479",
                    "current_stop_id": "40_55656",
                    "target_stop_id": "40_1121",
                    "y_residual_seconds": 95.0,
                }
                for _ in range(30)
            ]
        )
        self.assertGreater(prior.lookup("40_100479", "40_55656", "40_1121"), 60.0)

        obs_dt = datetime(2026, 12, 8, 16, 15, tzinfo=timezone.utc)  # 08:15 AM PT weekday peak
        feats = eta_model.extract_eta_features(
            {
                "route_id": "40_100479",
                "current_stop_id": "40_55656",
                "target_stop_id": "40_1121",
                "stops_away": 6,
                "observed_at": obs_dt,
                "scheduled_arrival": obs_dt + timedelta(minutes=14),
                "oba_predicted_arrival": obs_dt + timedelta(minutes=15),
                "has_active_alert": True,
            },
            segment_prior=prior,
        )
        self.assertEqual(len(feats), len(eta_model.FEATURE_NAMES))
        by_name = dict(zip(eta_model.FEATURE_NAMES, feats))
        self.assertEqual(by_name["route_is_line2"], 0.0)
        self.assertEqual(by_name["stops_away"], 6.0)
        self.assertEqual(by_name["current_schedule_deviation_sec"], 60.0)
        self.assertEqual(by_name["is_peak_commute"], 1.0)
        self.assertEqual(by_name["has_active_alert"], 1.0)
        self.assertIsNone(by_name["telemetry_age_sec"])
        self.assertIsNone(by_name["lead_train_headway_sec"])
        self.assertGreater(by_name["prior_segment_drift_sec"], 60.0)

    def test_chronological_split_has_zero_service_date_leakage(self):
        sql = eta_model.build_eta_training_examples_sql(
            "soundly-prod-515523.soundly_transit_usw1", lookback_days=60, max_samples=50000
        )
        self.assertNotIn("EXISTS (", sql)
        self.assertIn("LIMIT 50000", sql)

        records, _, _ = train_cli.generate_realistic_link_benchmark_dataset(
            num_days=10, trips_per_day=12
        )
        train_r, val_r, test_r = eta_model.chronological_split_by_date(records)
        train_dates = {r["service_date"] for r in train_r}
        val_dates = {r["service_date"] for r in val_r}
        test_dates = {r["service_date"] for r in test_r}

        self.assertTrue(train_dates and val_dates and test_dates)
        self.assertTrue(train_dates.isdisjoint(val_dates))
        self.assertTrue(train_dates.isdisjoint(test_dates))
        self.assertTrue(val_dates.isdisjoint(test_dates))
        self.assertLess(max(train_dates), min(val_dates))
        self.assertLess(max(val_dates), min(test_dates))

    def test_gbdt_beats_oba_out_of_sample_and_roundtrips_json_identically(self):
        records, fb_rows, realized_idx = train_cli.generate_realistic_link_benchmark_dataset(
            num_days=12, trips_per_day=30, seed=99
        )
        train_r, val_r, test_r = eta_model.chronological_split_by_date(records)
        model = eta_model.GBDTResidualModel(
            model_version="gbdt_unit_test",
            n_estimators=80,
            learning_rate=0.08,
            max_depth=4,
        ).fit(train_r, val_records=val_r)

        slices = eta_model.evaluate_eta_predictions(model, test_r, split_name="test")
        overall = next(
            s for s in slices if s.route_id == "ALL" and s.horizon_minutes_bucket == 0
        )
        self.assertLess(overall.gbdt_mae_seconds, overall.oba_mae_seconds * 0.75)
        self.assertGreater(overall.gbdt_within_60s_rate, overall.oba_within_60s_rate)
        self.assertLess(overall.gbdt_optimistic_early_rate, overall.oba_optimistic_early_rate)

        # Verify JSON serialization round-trip preserves exact predictions.
        reloaded = eta_model.GBDTResidualModel.from_dict(
            json.loads(json.dumps(model.to_dict()))
        )
        for sample in test_r[:25]:
            p1 = model.predict_record(sample)
            p2 = reloaded.predict_record(sample)
            self.assertEqual(p1["predicted_residual_seconds"], p2["predicted_residual_seconds"])

        # Verify causal physical travel-time floor prevents sub-zero remaining time when 4 stops away.
        now_dt = datetime(2026, 12, 8, 18, 0, tzinfo=timezone.utc)
        floored = reloaded.predict_record(
            {
                "route_id": "40_100479",
                "current_stop_id": "40_990005",
                "target_stop_id": "40_N23-T1",
                "stops_away": 4,
                "observed_at": now_dt,
                "scheduled_arrival": now_dt + timedelta(seconds=60),
                "oba_predicted_arrival": now_dt + timedelta(seconds=40),
                "current_schedule_deviation_sec": 300,
            }
        )
        rem = (floored["empirical_predicted_arrival"] - now_dt).total_seconds()
        self.assertGreaterEqual(rem, 4 * 35.0 - 0.1)

        # Verify rider feedback alignment scoring.
        upstream_idx = {
            (fb["service_date"], str(fb["trip_id"])): fb["_upstream_context"] for fb in fb_rows
        }
        gold_fb_rows, summary = eta_shadow.evaluate_model_against_rider_feedback(
            reloaded,
            fb_rows,
            realized_arrivals_index=realized_idx,
            upstream_obs_index=upstream_idx,
        )
        self.assertEqual(len(gold_fb_rows), len(fb_rows))
        self.assertGreater(summary["overall_agreement_rate"], 0.70)
        self.assertLess(summary["gbdt_feedback_mae_sec"], summary["oba_feedback_mae_sec"])


class ShadowModeAndFeedbackSyncTests(unittest.TestCase):
    def setUp(self):
        eta_shadow._SHADOW_BUFFER.clear()
        eta_shadow._SEEN_SHADOW_KEYS.clear()
        eta_shadow._CACHED_MODEL = None
        eta_shadow._CACHED_MODEL_LOADED_AT = 0.0

    def test_shadow_mode_never_mutates_arrivals_proxy_response_and_deduplicates(self):
        # Train a tiny fast model and point ETA_SHADOW_MODEL_PATH at a temp file.
        train_samples = [
            {
                "route_id": "40_100479",
                "current_stop_id": "40_55656",
                "target_stop_id": "40_1121",
                "stops_away": 5,
                "observed_at": "2026-12-01T16:00:00+00:00",
                "scheduled_arrival": "2026-12-01T16:12:00+00:00",
                "oba_predicted_arrival": "2026-12-01T16:13:00+00:00",
                "y_residual_seconds": 75.0,
            }
            for _ in range(45)
        ]
        tiny_model = eta_model.GBDTResidualModel(
            model_version="gbdt_shadow_test",
            n_estimators=10,
            min_child_samples=5,
        ).fit(train_samples)

        raw_oba_json = json.dumps(
            {
                "code": 200,
                "currentTime": 1796788190000,
                "data": {
                    "entry": {
                        "stopId": "40_1121",
                        "arrivalsAndDepartures": [
                            {
                                "tripId": "40_trip_shadow_1",
                                "routeId": "40_100479",
                                "routeShortName": "1 Line",
                                "tripHeadsign": "Lynnwood City Center",
                                "stopId": "40_1121",
                                "vehicleId": "40_211",
                                "numberOfStopsAway": 5,
                                "predicted": True,
                                "scheduledArrivalTime": 1796788910000,
                                "predictedArrivalTime": 1796788970000,
                                "tripStatus": {
                                    "nextStop": "40_55656",
                                    "nextStopTimeOffset": 45,
                                    "closestStop": "40_55656",
                                    "closestStopTimeOffset": 45,
                                    "scheduleDeviation": 60,
                                    "lastLocationUpdateTime": 1796788100000,
                                    "lastKnownLocation": {"lat": 47.538, "lon": -122.281},
                                },
                            }
                        ],
                    },
                    "references": {"situations": []},
                },
            }
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            model_path = Path(tmpdir) / "shadow_model.json"
            model_path.write_text(json.dumps(tiny_model.to_dict()), encoding="utf-8")

            upstream_resp = Mock(text=raw_oba_json)
            upstream_resp.raise_for_status.return_value = None
            req_mod = types.SimpleNamespace(
                get=Mock(return_value=upstream_resp), RequestException=Exception
            )

            env = {
                "ETA_SHADOW_ENABLED": "true",
                "ETA_SHADOW_MODEL_PATH": str(model_path),
                "ETA_SHADOW_BQ_WRITE": "false",
                "ETA_SHADOW_LOG_STDOUT": "false",
            }
            with patch.dict("os.environ", env, clear=False):
                body1, status1, _ = arrivals_proxy.resolve_arrivals(
                    stop_id="40_1121",
                    minutes_before=0,
                    minutes_after=60,
                    min_observed_at_ms=0,
                    api_key="k",
                    l1_cache={},
                    requests_module=req_mod,
                    now_fn=lambda: 1796788190.0,
                )
                # Second upstream call within the same minute must be deduplicated in shadow buffer.
                body2, status2, _ = arrivals_proxy.resolve_arrivals(
                    stop_id="40_1121",
                    minutes_before=0,
                    minutes_after=60,
                    min_observed_at_ms=0,
                    api_key="k",
                    l1_cache={},
                    requests_module=req_mod,
                    now_fn=lambda: 1796788205.0,
                )

            self.assertEqual(status1, 200)
            self.assertEqual(status2, 200)
            # Byte-for-byte identical unmodified OneBusAway payload sent to iOS clients!
            self.assertEqual(body1, raw_oba_json)
            self.assertEqual(body2, raw_oba_json)
            self.assertEqual(len(eta_shadow._SHADOW_BUFFER), 1)
            logged = eta_shadow._SHADOW_BUFFER[0]
            self.assertEqual(logged["model_version"], "gbdt_shadow_test")
            self.assertGreater(logged["predicted_residual_seconds"], 30.0)
            self.assertEqual(
                set(logged.keys()),
                {name for name, _, _ in elt_pipeline.SILVER_SHADOW_PREDS_SCHEMA},
            )

            # Verify immediate `insert_rows_json` persistence when BigQuery writing is enabled.
            fake_bq = Mock()
            fake_bq.project = "soundly-prod-515523"
            fake_bq.insert_rows_json.return_value = []
            eta_shadow._SEEN_SHADOW_KEYS.clear()
            eta_shadow._SHADOW_BUFFER.clear()
            flushed = eta_shadow.observe_oba_stop_response_shadow(
                raw_oba_json,
                stop_id="40_1121",
                bq_client=fake_bq,
                model=tiny_model,
                now_fn=lambda: 1796788300.0,
            )
            self.assertEqual(flushed, 1)
            self.assertEqual(len(eta_shadow._SHADOW_BUFFER), 0)
            fake_bq.insert_rows_json.assert_called_once()

            # Verify live serving (`ETA_LIVE_SERVING_ENABLED=true`) rewrites predictedArrivalTime,
            # preserves obaPredictedArrivalTime, emits X-Soundly-ETA-Model, and caches in L1.
            live_env = {
                "ETA_LIVE_SERVING_ENABLED": "true",
                "ETA_SHADOW_ENABLED": "true",
                "ETA_SHADOW_MODEL_PATH": str(model_path),
                "ETA_SHADOW_BQ_WRITE": "false",
                "ETA_SHADOW_LOG_STDOUT": "false",
            }
            eta_shadow._SEEN_SHADOW_KEYS.clear()
            eta_shadow._SHADOW_BUFFER.clear()
            live_l1 = {}
            with patch.dict("os.environ", live_env, clear=False):
                live_body, live_status, live_hdrs = arrivals_proxy.resolve_arrivals(
                    stop_id="40_1121",
                    minutes_before=0,
                    minutes_after=60,
                    min_observed_at_ms=0,
                    api_key="k",
                    l1_cache=live_l1,
                    requests_module=req_mod,
                    now_fn=lambda: 1796788400.0,
                )
                cached_body, _, cached_hdrs = arrivals_proxy.resolve_arrivals(
                    stop_id="40_1121",
                    minutes_before=0,
                    minutes_after=60,
                    min_observed_at_ms=0,
                    api_key="k",
                    l1_cache=live_l1,
                    requests_module=req_mod,
                    now_fn=lambda: 1796788402.0,
                )

            self.assertEqual(live_status, 200)
            self.assertEqual(live_hdrs.get("X-Soundly-ETA-Model"), "gbdt_shadow_test")
            self.assertEqual(cached_hdrs.get("X-Soundly-ETA-Model"), "gbdt_shadow_test")
            self.assertEqual(live_body, cached_body)
            decoded_live = json.loads(live_body)
            item = decoded_live["data"]["entry"]["arrivalsAndDepartures"][0]
            self.assertEqual(item["obaPredictedArrivalTime"], 1796788970000)
            self.assertGreater(item["predictedArrivalTime"], 1796788970000 + 30000)
            self.assertEqual(item["empiricalModelVersion"], "gbdt_shadow_test")
            self.assertAlmostEqual(
                (item["predictedArrivalTime"] - item["obaPredictedArrivalTime"]) / 1000.0,
                item["empiricalResidualSeconds"],
                places=1,
            )

    def test_firestore_feedback_parser_hashes_uid_and_filters_categories(self):
        self.assertIsNone(
            eta_shadow.parse_firestore_feedback_doc("doc_bug", {"category": "bug"})
        )
        raw_uid = "firebase_secret_uid_abc123"
        parsed = eta_shadow.parse_firestore_feedback_doc(
            "doc_acc_1",
            {
                "uid": raw_uid,
                "category": "arrival_accuracy",
                "accuracyRating": "late",
                "environment": "app_store",
                "createdAt": datetime(2026, 12, 8, 20, 0, tzinfo=timezone.utc),
                "watchedTrain": {
                    "boardingStationName": "Symphony Station",
                    "lineLabel": "1 Line",
                    "headsign": "Lynnwood City Center",
                    "tripID": "40_trip_77",
                    "vehicleID": "40_109",
                    "scheduledArrivalTimeMs": 1796759700000,
                    "predictedArrivalTimeMs": 1796759760000,
                    "expectedArrivalTimeMs": 1796759760000,
                    "promptedAtTimeMs": 1796759820000,
                    "isRealtimePredicted": True,
                },
            },
        )
        self.assertIsNotNone(parsed)
        self.assertNotIn(raw_uid, json.dumps(parsed))
        self.assertEqual(parsed["accuracy_rating"], "late")
        self.assertEqual(
            set(parsed.keys()),
            {name for name, _, _ in elt_pipeline.SILVER_RIDER_FEEDBACK_SCHEMA},
        )


if __name__ == "__main__":
    unittest.main()
