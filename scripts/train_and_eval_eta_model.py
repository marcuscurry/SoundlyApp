#!/usr/bin/env python3
"""Train, Chronologically Backtest, & Shadow-Publish Soundly's Empirical Link GBDT ETA Model.

Usage:
  # 1. Offline schema & SQL dry-run validation (no GCP network calls):
  ./functions/soundly_venv/bin/python scripts/train_and_eval_eta_model.py --dry-run

  # 2. Local multi-day Seattle Link 1 Line & 2 Line simulation benchmark + rider feedback scorecard:
  ./functions/soundly_venv/bin/python scripts/train_and_eval_eta_model.py --local-benchmark

  # 3. Train & backtest on live `us-west1` BigQuery trajectories + evaluate rider feedback:
  ./functions/soundly_venv/bin/python scripts/train_and_eval_eta_model.py \
      --project soundly-prod-515523 \
      --days 60 \
      --eval-feedback \
      --publish-shadow
"""

from __future__ import annotations

import argparse
import gzip
import io
import json
import random
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

ROOT_DIR = Path(__file__).resolve().parents[1]
FUNCTIONS_DIR = ROOT_DIR / "functions"
sys.path.insert(0, str(FUNCTIONS_DIR))

import collector  # noqa: E402
import elt_pipeline  # noqa: E402
import eta_model  # noqa: E402
import eta_shadow  # noqa: E402
import gtfs_static  # noqa: E402

PACIFIC = ZoneInfo("America/Los_Angeles")


def generate_realistic_link_benchmark_dataset(
    *,
    num_days: int = 14,
    trips_per_day: int = 44,
    seed: int = 20261208,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[tuple[str, str, str], datetime]]:
    """Simulate realistic Seattle Link 1 Line & 2 Line delay physics + Watched-Train rider feedback.

    Modeled physical effects that OneBusAway's constant-deviation assumption misses:
      1. Rainier Valley Surface Corridor (`ZONE_RAINIER_SURFACE` -> Downtown/North):
         At-grade MLK Jr Way traffic signals add +45s to +155s cumulative drift during weekday
         peak commute hours (`7-9:30 AM`, `4-6:30 PM`), proportional to remaining surface stops.
      2. Downtown Seattle Transit Tunnel Stale Telemetry (`telemetry_age_sec > 75s`):
         Frozen track-circuit packets under Downtown mask ongoing dwell/merge accumulation.
      3. Central Merge Headway Bunching (`lead_train_headway_sec < 210s` into ID/Chinatown-Capitol Hill):
         Close following headways trigger automatic train protection (ATP) signal holds (+40s to +110s).
      4. Northgate -> Lynnwood Aerial Schedule Padding Recovery:
         Already-delayed northbound trains (`current_schedule_deviation_sec > 120s`) recover -35s to -85s
         across the high-speed grade-separated North corridor.
      5. Active Service Alerts (`has_active_alert = True`):
         Single-tracking / signal disruptions add systematic positive delay drift per stop away.
    """
    rng = random.Random(seed)
    start_date = datetime(2026, 11, 20, 12, 0, tzinfo=PACIFIC).date()

    line1_nb = [s[1] for s in reversed(eta_model.STATION_CATALOG[:26])]
    line1_sb = [s[2] for s in eta_model.STATION_CATALOG[:26]]
    line2_nb = [s[1] for s in reversed(eta_model.STATION_CATALOG[:13] + eta_model.STATION_CATALOG[26:])]
    line2_sb = [s[2] for s in (eta_model.STATION_CATALOG[:13] + eta_model.STATION_CATALOG[26:])]

    records: list[dict[str, Any]] = []
    feedback_rows: list[dict[str, Any]] = []
    realized_index: dict[tuple[str, str, str], datetime] = {}

    for day_offset in range(num_days):
        svc_date = start_date + timedelta(days=day_offset)
        svc_date_str = svc_date.isoformat()
        is_wknd = svc_date.weekday() >= 5
        alert_day = (day_offset in (3, 9, 13))

        for t_idx in range(trips_per_day):
            is_line2 = (t_idx % 3 == 0)
            route_id = eta_model.LINE_2_ROUTE_ID if is_line2 else eta_model.LINE_1_ROUTE_ID
            route_name = "2 Line" if is_line2 else "1 Line"
            going_north = (t_idx % 2 == 0)

            if is_line2:
                stops = line2_nb if going_north else line2_sb
                headsign = "Lynnwood City Center" if going_north else "Downtown Redmond"
            else:
                stops = line1_nb if going_north else line1_sb
                headsign = "Lynnwood City Center" if going_north else "Federal Way Downtown"

            hour_pt = rng.choice([7, 8, 8, 9, 12, 15, 16, 17, 17, 18, 21])
            minute_pt = rng.randint(0, 59)
            trip_start_pt = datetime(
                svc_date.year, svc_date.month, svc_date.day, hour_pt, minute_pt, tzinfo=PACIFIC
            )
            trip_start_utc = trip_start_pt.astimezone(timezone.utc)
            trip_id = f"40_sim_{svc_date_str}_{t_idx:03d}"
            vehicle_id = f"40_{200 + (t_idx % 60)}"

            is_peak = (not is_wknd) and (7 <= hour_pt <= 9 or 16 <= hour_pt <= 18)
            has_alert = alert_day and (hour_pt in (8, 9, 17, 18))
            lead_headway = rng.uniform(110.0, 220.0) if is_peak and (t_idx % 4 == 1) else rng.uniform(360.0, 620.0)
            curr_dev = rng.gauss(35.0 if is_peak else 5.0, 65.0)
            prev_dev = curr_dev - rng.gauss(0.0, 12.0)

            # Sample 5 upstream->downstream trajectory pairs along this trip.
            max_idx = len(stops) - 1
            for _sample in range(5):
                curr_i = rng.randint(0, max(0, max_idx - 2))
                stops_away = rng.randint(1, min(9, max_idx - curr_i))
                targ_i = curr_i + stops_away
                curr_stop = stops[curr_i]
                targ_stop = stops[targ_i]

                curr_zone = eta_model.classify_corridor_zone(curr_stop, route_id=route_id)
                targ_zone = eta_model.classify_corridor_zone(targ_stop, route_id=route_id)

                obs_dt = trip_start_utc + timedelta(seconds=curr_i * 150)
                sched_target_dt = obs_dt + timedelta(seconds=stops_away * 150 + rng.uniform(-15.0, 20.0))
                oba_pred_dt = sched_target_dt + timedelta(seconds=curr_dev)

                # Simulate telemetry staleness in Downtown tunnel vs surface GPS.
                if curr_zone == eta_model.ZONE_DOWNTOWN_TUNNEL:
                    telemetry_age = rng.uniform(55.0, 185.0)
                else:
                    telemetry_age = rng.uniform(3.0, 28.0)

                # Ground-truth physical residual drift between current_stop and target_stop:
                drift = 0.0
                if curr_zone == eta_model.ZONE_RAINIER_SURFACE:
                    surface_hops = min(stops_away, 5)
                    drift += surface_hops * (22.0 if is_peak else 9.0)
                if telemetry_age > 75.0:
                    drift += 0.42 * (telemetry_age - 60.0)
                if lead_headway < 210.0 and targ_zone in (
                    eta_model.ZONE_DOWNTOWN_TUNNEL,
                    eta_model.ZONE_NORTH,
                ):
                    drift += (210.0 - lead_headway) * 0.55
                if (
                    going_north
                    and targ_zone == eta_model.ZONE_NORTH
                    and curr_zone in (eta_model.ZONE_DOWNTOWN_TUNNEL, eta_model.ZONE_NORTH)
                    and curr_dev > 110.0
                ):
                    # Schedule padding recovery on grade-separated Northgate-Lynnwood segment.
                    drift -= min(95.0, 0.38 * (curr_dev - 80.0) + 7.0 * stops_away)
                if has_alert:
                    drift += 14.0 * stops_away + 35.0
                if is_line2 and curr_zone == eta_model.ZONE_EASTSIDE_2LINE and curr_dev > 90.0:
                    drift -= min(55.0, 0.25 * (curr_dev - 60.0))

                momentum = curr_dev - prev_dev
                drift += 0.30 * momentum
                noise = rng.gauss(0.0, 18.0 + 1.8 * stops_away)
                y_residual = round(drift + noise, 2)
                actual_dt = oba_pred_dt + timedelta(seconds=y_residual)

                curr_meta = eta_model.STOP_METADATA[curr_stop]
                targ_meta = eta_model.STOP_METADATA[targ_stop]

                rec = {
                    "service_date": svc_date_str,
                    "observed_at": obs_dt.isoformat(),
                    "route_id": route_id,
                    "route_name": route_name,
                    "trip_id": trip_id,
                    "direction_id": "1" if going_north else "0",
                    "headsign": headsign,
                    "vehicle_id": vehicle_id,
                    "current_stop_id": curr_stop,
                    "target_stop_id": targ_stop,
                    "target_stop_name": targ_meta["station_name"],
                    "stops_away": stops_away,
                    "scheduled_arrival": sched_target_dt.isoformat(),
                    "oba_predicted_arrival": oba_pred_dt.isoformat(),
                    "actual_arrival": actual_dt.isoformat(),
                    "current_schedule_deviation_sec": round(curr_dev, 1),
                    "deviation_momentum_sec": round(momentum, 1),
                    "next_stop_offset_sec": rng.randint(20, 135),
                    "closest_stop_offset_sec": rng.randint(-60, 60),
                    "telemetry_age_sec": round(telemetry_age, 1),
                    "track_lat": curr_meta["lat"],
                    "track_lon": curr_meta["lon"],
                    "target_stop_lat": targ_meta["lat"],
                    "target_stop_lon": targ_meta["lon"],
                    "lead_train_headway_sec": round(lead_headway, 1),
                    "has_active_alert": has_alert,
                    "y_residual_seconds": y_residual,
                }
                records.append(rec)

                # On holdout test days, emit simulated rider Watched-Train feedback on ~25% of watches.
                if day_offset >= num_days - 3 and _sample == 0 and rng.random() < 0.65:
                    realized_index[(svc_date_str, trip_id, targ_stop)] = actual_dt
                    if y_residual >= 55.0:
                        rating = "late"
                    elif y_residual <= -55.0:
                        rating = "early"
                    else:
                        rating = "on_time"
                    feedback_rows.append(
                        {
                            "service_date": svc_date_str,
                            "feedback_id": f"fb_{svc_date_str}_{t_idx:03d}",
                            "created_at": (actual_dt + timedelta(seconds=30)).isoformat(),
                            "uid_hash": eta_shadow.hash_uid_for_analytics(f"rider_{t_idx}"),
                            "accuracy_rating": rating,
                            "boarding_station_name": targ_meta["station_name"],
                            "line_label": route_name,
                            "headsign": headsign,
                            "trip_id": trip_id,
                            "vehicle_id": vehicle_id,
                            "scheduled_arrival": sched_target_dt.isoformat(),
                            "oba_predicted_arrival": oba_pred_dt.isoformat(),
                            "app_expected_arrival": oba_pred_dt.isoformat(),
                            "prompted_at": actual_dt.isoformat(),
                            "is_realtime_predicted": True,
                            "environment": "app_store",
                            "_upstream_context": rec,
                        }
                    )

    return records, feedback_rows, realized_index


def print_backtest_table(slices: list[eta_model.EtaBacktestSlice], title: str) -> None:
    print(f"\n=== {title} ===")
    header = (
        f"{'Route':<10} {'Horizon':<8} {'Samples':>7} "
        f"{'OBA MAE':>9} {'GBDT MAE':>9} {'Gain %':>8} "
        f"{'OBA P90':>9} {'GBDT P90':>9} "
        f"{'<=60s OBA->GBDT':>17} {'OptEarly OBA->GBDT':>19}"
    )
    print(header)
    print("-" * len(header))
    for s in slices:
        h_label = "ALL" if s.horizon_minutes_bucket == 0 else f"{s.horizon_minutes_bucket}m"
        r_label = "1 Line" if s.route_id == eta_model.LINE_1_ROUTE_ID else (
            "2 Line" if s.route_id == eta_model.LINE_2_ROUTE_ID else s.route_id
        )
        w60 = f"{s.oba_within_60s_rate*100:4.1f}%->{s.gbdt_within_60s_rate*100:4.1f}%"
        opt = f"{s.oba_optimistic_early_rate*100:4.1f}%->{s.gbdt_optimistic_early_rate*100:4.1f}%"
        print(
            f"{r_label:<10} {h_label:<8} {s.sample_count:>7d} "
            f"{s.oba_mae_seconds:>8.1f}s {s.gbdt_mae_seconds:>8.1f}s {s.mae_improvement_pct:>+7.1f}% "
            f"{s.oba_p90_abs_error_seconds:>8.1f}s {s.gbdt_p90_abs_error_seconds:>8.1f}s "
            f"{w60:>17} {opt:>19}"
        )


def save_model_local(model: eta_model.GBDTResidualModel, path_str: str) -> None:
    out_path = Path(path_str)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    raw = json.dumps(model.to_dict(), indent=2, sort_keys=True).encode("utf-8")
    if out_path.name.endswith(".gz"):
        out_path.write_bytes(gzip.compress(raw, compresslevel=6))
    else:
        out_path.write_bytes(raw)
    print(f"[model] Saved serialized GBDT artifact to {out_path} ({out_path.stat().st_size} bytes).")


def persist_backtest_metrics_bq(
    bq_client,
    dataset_ref: str,
    model_version: str,
    slices: list[eta_model.EtaBacktestSlice],
) -> int:
    from google.cloud import bigquery

    if not slices:
        return 0
    now_iso = datetime.now(timezone.utc).isoformat()
    buf = io.BytesIO()
    for s in slices:
        row = s.to_bq_row(model_version=model_version, evaluated_at_iso=now_iso)
        buf.write((json.dumps(row, separators=(",", ":")) + "\n").encode("utf-8"))
    buf.seek(0)

    target_tbl = f"{dataset_ref}.{elt_pipeline.GOLD_ETA_BACKTEST_TABLE}"
    cfg = bigquery.LoadJobConfig(
        source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
        write_disposition=bigquery.WriteDisposition.WRITE_APPEND,
        schema=[
            bigquery.SchemaField(n, k, mode=m)
            for n, k, m in elt_pipeline.GOLD_ETA_BACKTEST_SCHEMA
        ],
    )
    bq_client.load_table_from_file(
        buf, target_tbl, location=collector.DATASET_LOCATION, job_config=cfg
    ).result()
    return len(slices)


def run_shadow_report(bq_client, fs_client, dataset_ref: str, days: int) -> int:
    """Query live `silver_eta_shadow_predictions` vs `silver_stop_arrivals` & rider feedback."""
    elt_pipeline.ensure_silver_and_gold_objects(bq_client)
    eta_shadow.sync_and_evaluate_rider_feedback(bq_client=bq_client, fs_client=fs_client, lookback_days=days)

    inv_sql = f"""
    SELECT
      COUNT(*) AS total_shadow_rows,
      COUNT(DISTINCT trip_id) AS distinct_trips,
      COUNT(DISTINCT stop_id) AS distinct_stops,
      MIN(observed_at) AS first_seen,
      MAX(observed_at) AS last_seen
    FROM `{dataset_ref}.{elt_pipeline.SILVER_SHADOW_PREDS_TABLE}`
    WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(days)} DAY)
    """
    inv = next(iter(bq_client.query(inv_sql, location=collector.DATASET_LOCATION).result(timeout=30)))
    print("=== LIVE SHADOW MODE STATUS ===", flush=True)
    print(
        f"  Logged Shadow Predictions: {inv['total_shadow_rows']:,} "
        f"(trips={inv['distinct_trips']:,}, stops={inv['distinct_stops']:,})",
        flush=True,
    )
    print(f"  Window Observed:           {inv['first_seen']} .. {inv['last_seen']}", flush=True)

    if not inv["total_shadow_rows"]:
        print(
            "\n  No live shadow predictions logged yet. Deploy Cloud Functions (`firebase deploy --only functions -P prod`) "
            "and open stations in Soundly to accumulate live shadow traffic.",
            flush=True,
        )
        return 0

    score_sql = f"""
    WITH joined AS (
      SELECT
        s.route_id,
        CASE
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 1 AND 3 THEN 2
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 4 AND 7 THEN 5
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 8 AND 12 THEN 10
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 13 AND 18 THEN 15
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 19 AND 25 THEN 20
          ELSE NULL
        END AS horizon_bucket,
        TIMESTAMP_DIFF(a.predicted_arrival, s.oba_predicted_arrival, SECOND) AS oba_lag,
        TIMESTAMP_DIFF(a.predicted_arrival, s.empirical_predicted_arrival, SECOND) AS emp_lag
      FROM `{dataset_ref}.{elt_pipeline.SILVER_SHADOW_PREDS_TABLE}` s
      INNER JOIN `{dataset_ref}.{elt_pipeline.SILVER_ARRIVALS_TABLE}` a
        ON a.service_date = s.service_date
       AND a.trip_id = s.trip_id
       AND a.stop_id = s.stop_id
      WHERE s.service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(days)} DAY)
        AND a.predicted_arrival IS NOT NULL
        AND s.observed_at <= a.observed_at
    ),
    expanded AS (
      SELECT 'ALL' AS route_id, 0 AS horizon_bucket, oba_lag, emp_lag FROM joined WHERE horizon_bucket IS NOT NULL
      UNION ALL
      SELECT 'ALL' AS route_id, horizon_bucket, oba_lag, emp_lag FROM joined WHERE horizon_bucket IS NOT NULL
      UNION ALL
      SELECT route_id, 0 AS horizon_bucket, oba_lag, emp_lag FROM joined WHERE horizon_bucket IS NOT NULL
      UNION ALL
      SELECT route_id, horizon_bucket, oba_lag, emp_lag FROM joined WHERE horizon_bucket IS NOT NULL
    )
    SELECT
      route_id,
      horizon_bucket,
      COUNT(*) AS n,
      AVG(ABS(oba_lag)) AS oba_mae,
      AVG(ABS(emp_lag)) AS emp_mae,
      SAFE_DIVIDE(AVG(ABS(oba_lag)) - AVG(ABS(emp_lag)), NULLIF(AVG(ABS(oba_lag)), 0)) * 100.0 AS gain_pct,
      CAST(APPROX_QUANTILES(ABS(oba_lag), 100)[OFFSET(50)] AS FLOAT64) AS oba_p50,
      CAST(APPROX_QUANTILES(ABS(emp_lag), 100)[OFFSET(50)] AS FLOAT64) AS emp_p50,
      CAST(APPROX_QUANTILES(ABS(oba_lag), 100)[OFFSET(90)] AS FLOAT64) AS oba_p90,
      CAST(APPROX_QUANTILES(ABS(emp_lag), 100)[OFFSET(90)] AS FLOAT64) AS emp_p90,
      AVG(IF(ABS(oba_lag) <= 60, 1.0, 0.0)) AS oba_w60,
      AVG(IF(ABS(emp_lag) <= 60, 1.0, 0.0)) AS emp_w60,
      AVG(IF(oba_lag > 45, 1.0, 0.0)) AS oba_opt,
      AVG(IF(emp_lag > 45, 1.0, 0.0)) AS emp_opt
    FROM expanded
    GROUP BY route_id, horizon_bucket
    ORDER BY IF(route_id = 'ALL', 0, 1), route_id, horizon_bucket
    """
    slices: list[eta_model.EtaBacktestSlice] = []
    for r in bq_client.query(score_sql, location=collector.DATASET_LOCATION).result(timeout=60):
        slices.append(
            eta_model.EtaBacktestSlice(
                split_name="live_shadow",
                route_id=r["route_id"],
                horizon_minutes_bucket=int(r["horizon_bucket"]),
                sample_count=int(r["n"]),
                oba_mae_seconds=float(r["oba_mae"] or 0.0),
                gbdt_mae_seconds=float(r["emp_mae"] or 0.0),
                mae_improvement_pct=float(r["gain_pct"] or 0.0),
                oba_p50_abs_error_seconds=float(r["oba_p50"] or 0.0),
                gbdt_p50_abs_error_seconds=float(r["emp_p50"] or 0.0),
                oba_p90_abs_error_seconds=float(r["oba_p90"] or 0.0),
                gbdt_p90_abs_error_seconds=float(r["emp_p90"] or 0.0),
                oba_within_60s_rate=float(r["oba_w60"] or 0.0),
                gbdt_within_60s_rate=float(r["emp_w60"] or 0.0),
                oba_optimistic_early_rate=float(r["oba_opt"] or 0.0),
                gbdt_optimistic_early_rate=float(r["emp_opt"] or 0.0),
            )
        )

    if slices:
        print_backtest_table(slices, "LIVE SHADOW PREDICTIONS VS. REALIZED STOP ARRIVALS")
        overall = next((s for s in slices if s.route_id == "ALL" and s.horizon_minutes_bucket == 0), None)
        short_2m = next((s for s in slices if s.route_id == "ALL" and s.horizon_minutes_bucket == 2), None)
        ready = (
            overall is not None
            and overall.sample_count >= 250
            and overall.mae_improvement_pct >= 10.0
            and (short_2m is None or short_2m.gbdt_mae_seconds <= short_2m.oba_mae_seconds)
        )
        verdict = "READY TO PROMOTE TO LIVE APP" if ready else "COLLECTING MORE SHADOW SAMPLES (target >= 250 matched arrivals)"
        print(f"\n  Promotion Gate Verdict: {verdict}", flush=True)
    else:
        print(
            "\n  Shadow predictions logged, awaiting hourly `transform_silver_elt` to materialize matching final `silver_stop_arrivals`.",
            flush=True,
        )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Train, Chronologically Backtest, and Shadow-Deploy Soundly Empirical GBDT ETA Model"
    )
    parser.add_argument("--project", default="soundly-prod-515523", help="GCP project ID")
    parser.add_argument("--days", type=int, default=60, help="Lookback days in BigQuery Silver")
    parser.add_argument("--dry-run", action="store_true", help="Validate SQL, BQML DDL, and schemas offline")
    parser.add_argument(
        "--local-benchmark",
        action="store_true",
        help="Run realistic 14-day Seattle Link 1 Line & 2 Line chronological backtest + rider feedback benchmark locally",
    )
    parser.add_argument("--n-estimators", type=int, default=120, help="Max GBDT boosting rounds")
    parser.add_argument("--learning-rate", type=float, default=0.07, help="GBDT shrinkage rate")
    parser.add_argument("--max-depth", type=int, default=4, help="Max regression tree depth")
    parser.add_argument(
        "--max-samples",
        type=int,
        default=50000,
        help="Max stratified trajectory examples streamed from BigQuery to Python (0 = unlimited)",
    )
    parser.add_argument("--save-model", default="", help="Optional local path to save trained model JSON(.gz)")
    parser.add_argument(
        "--publish-shadow",
        action="store_true",
        help="Upload winning GBDT artifact to GCS Bronze and activate Firestore `eta_models/active` for shadow scoring",
    )
    parser.add_argument(
        "--force-publish",
        action="store_true",
        help="Allow shadow publish even if out-of-sample test MAE does not beat OneBusAway",
    )
    parser.add_argument(
        "--eval-feedback",
        action="store_true",
        help="Sync Firestore `arrival_accuracy` Watched-Train feedback to BigQuery and score shadow model alignment",
    )
    parser.add_argument(
        "--shadow-report",
        action="store_true",
        help="Inspect live shadow-mode scorecard (`silver_eta_shadow_predictions` vs realized arrivals & rider feedback) without retraining",
    )
    parser.add_argument(
        "--backfill-silver-telemetry",
        action="store_true",
        help="Re-extract track-circuit & distance-along-trip columns from `bronze_oba_raw_batches` across `--days` and refresh Gold accuracy marts before training",
    )
    parser.add_argument(
        "--run-bqml",
        action="store_true",
        help="Also train native in-warehouse BigQuery ML `BOOSTED_TREE_REGRESSOR` model for comparison",
    )
    args = parser.parse_args()

    dataset_ref = f"{args.project}.{collector.DATASET_ID}"
    max_samples = args.max_samples if args.max_samples > 0 else None
    train_sql = eta_model.build_eta_training_examples_sql(
        dataset_ref, lookback_days=args.days, max_samples=max_samples
    )
    bqml_sql = eta_model.build_bqml_boosted_tree_sql(dataset_ref, lookback_days=args.days)

    if args.dry_run:
        print("=== EMPIRICAL ETA GBDT DRY-RUN VALIDATION ===")
        print(f"Project / Dataset: {dataset_ref} (location={collector.DATASET_LOCATION})")
        print(f"Feature Count:     {len(eta_model.FEATURE_NAMES)} canonical features")
        print(f"Features:          {', '.join(eta_model.FEATURE_NAMES)}")
        print(f"Stations Indexed:  {len(eta_model.STATION_CATALOG)} Link station pairs ({len(eta_model.STOP_METADATA)} platform stop IDs)")
        print(f"Training SQL len:  {len(train_sql)} chars")
        print(f"BQML DDL len:      {len(bqml_sql)} chars")
        assert "y_residual_seconds" in train_sql
        assert "BOOSTED_TREE_REGRESSOR" in bqml_sql
        print("Dry-run checks passed.")
        return 0

    model_version = f"gbdt_{datetime.now(timezone.utc).strftime('%Y%m%d_%H%M%S')}"

    if args.local_benchmark:
        started = time.time()
        records, fb_rows, realized_idx = generate_realistic_link_benchmark_dataset()
        train_recs, val_recs, test_recs = eta_model.chronological_split_by_date(records)

        model = eta_model.GBDTResidualModel(
            model_version=model_version,
            n_estimators=args.n_estimators,
            learning_rate=args.learning_rate,
            max_depth=args.max_depth,
        )
        model.fit(train_recs, val_records=val_recs)
        fit_ms = int((time.time() - started) * 1000)

        print(
            f"Trained `{model.model_version}` in {fit_ms}ms | "
            f"Train={len(train_recs)} Val={len(val_recs)} Test={len(test_recs)} | "
            f"Trees={len(model.trees)} BaseScore={model.base_score:+.1f}s"
        )

        test_slices = eta_model.evaluate_eta_predictions(model, test_recs, split_name="test")
        print_backtest_table(test_slices, "CHRONOLOGICAL OUT-OF-SAMPLE TEST BACKTEST (DAYS 13-14)")

        print("\n=== TOP GAIN FEATURE IMPORTANCES ===")
        for fname, gain in list(model.feature_importances().items())[:10]:
            print(f"  {fname:<32} {gain*100:5.1f}%")

        upstream_idx = {
            (fb["service_date"], str(fb["trip_id"])): fb["_upstream_context"] for fb in fb_rows
        }
        _, fb_summary = eta_shadow.evaluate_model_against_rider_feedback(
            model,
            fb_rows,
            realized_arrivals_index=realized_idx,
            upstream_obs_index=upstream_idx,
        )
        print("\n=== SHADOW EVALUATION VS. RIDER WATCHED-TRAIN FEEDBACK ===")
        print(f"  Rider Feedback Events:         {fb_summary['total_feedback_events']}")
        print(f"  Overall Directional Agreement: {fb_summary['overall_agreement_rate']*100:.1f}%")
        print(f"  Late/Early Discrepancy Recall: {fb_summary['late_early_capture_rate']*100:.1f}%")
        print(
            f"  Realized MAE on Watched Trips: "
            f"OBA {fb_summary['oba_feedback_mae_sec']}s -> GBDT {fb_summary['gbdt_feedback_mae_sec']}s"
        )

        if args.save_model:
            save_model_local(model, args.save_model)
        return 0

    # Live GCP Training & Evaluation Mode
    from google.auth import exceptions as auth_exceptions
    from google.cloud import bigquery, firestore, storage

    try:
        bq_client = bigquery.Client(project=args.project, location=collector.DATASET_LOCATION)
        storage_client = storage.Client(project=args.project)
        fs_client = firestore.Client(project=args.project)
    except auth_exceptions.DefaultCredentialsError:
        print(
            "ERROR: Google Cloud Application Default Credentials (ADC) are not configured.\n"
            "Run `gcloud auth application-default login` or set `GOOGLE_APPLICATION_CREDENTIALS`.",
            file=sys.stderr,
        )
        return 1

    if args.shadow_report:
        return run_shadow_report(bq_client, fs_client, dataset_ref, args.days)

    print("[0/4] Verifying BigQuery Silver/Gold & Static GTFS tables in `us-west1`...", flush=True)
    gtfs_static.ensure_gtfs_tables(bq_client, dataset_ref)
    elt_pipeline.ensure_silver_and_gold_objects(bq_client)

    if args.backfill_silver_telemetry:
        print(
            f"[+] Backfilling 6 track-circuit telemetry columns from `bronze_oba_raw_batches` "
            f"(lookback={args.days} days)...",
            flush=True,
        )
        bf_started = time.time()
        elt_pipeline.run_silver_elt(lookback_days=args.days, bq_client=bq_client)
        gold_sql = elt_pipeline.build_gold_transaction_sql(dataset_ref)
        bq_client.query(gold_sql, location=collector.DATASET_LOCATION).result(timeout=180)
        cov_sql = f"""
        SELECT
          COUNT(*) AS total_obs,
          COUNTIF(closest_stop_offset_seconds IS NOT NULL) AS with_closest_offset,
          COUNTIF(track_location_updated_at IS NOT NULL) AS with_track_ts,
          COUNTIF(distance_along_trip_meters IS NOT NULL) AS with_dist_along_trip
        FROM `{dataset_ref}.{elt_pipeline.SILVER_OBS_TABLE}`
        WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(args.days)} DAY)
        """
        cov = next(iter(bq_client.query(cov_sql, location=collector.DATASET_LOCATION).result(timeout=30)))
        print(
            f"      Silver telemetry backfill + Gold horizon mart refresh completed in {time.time() - bf_started:.1f}s:\n"
            f"      closest_stop_offset={cov['with_closest_offset']:,}/{cov['total_obs']:,} | "
            f"track_location_ts={cov['with_track_ts']:,}/{cov['total_obs']:,} | "
            f"distance_along_trip={cov['with_dist_along_trip']:,}/{cov['total_obs']:,}",
            flush=True,
        )

    preflight_sql = f"""
    SELECT
      (SELECT COUNT(*) FROM `{dataset_ref}.{elt_pipeline.SILVER_OBS_TABLE}`
       WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(args.days)} DAY)) AS obs_rows,
      (SELECT COUNT(*) FROM `{dataset_ref}.{elt_pipeline.SILVER_ARRIVALS_TABLE}`
       WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(args.days)} DAY)) AS arr_rows,
      (SELECT MIN(service_date) FROM `{dataset_ref}.{elt_pipeline.SILVER_ARRIVALS_TABLE}`
       WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(args.days)} DAY)) AS min_date,
      (SELECT MAX(service_date) FROM `{dataset_ref}.{elt_pipeline.SILVER_ARRIVALS_TABLE}`
       WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(args.days)} DAY)) AS max_date
    """
    pf = next(iter(bq_client.query(preflight_sql, location=collector.DATASET_LOCATION).result(timeout=30)))
    print(
        f"      Silver inventory (last {args.days}d): "
        f"observations={pf['obs_rows']:,} | stop_arrivals={pf['arr_rows']:,} | "
        f"date_span={pf['min_date']}..{pf['max_date']}",
        flush=True,
    )

    if pf["arr_rows"] == 0 and pf["obs_rows"] > 0:
        print("      `silver_stop_arrivals` is empty while observations exist; materializing Silver ELT now...", flush=True)
        elt_pipeline.run_silver_elt(lookback_days=args.days, bq_client=bq_client)

    cap_note = f"stratified cap={max_samples:,}" if max_samples else "uncapped"
    print(
        f"[1/4] Querying `{dataset_ref}` trajectory examples (last {args.days} days, {cap_note})...",
        flush=True,
    )
    q_started = time.time()
    query_job = bq_client.query(train_sql, location=collector.DATASET_LOCATION)
    print(f"      BigQuery job `{query_job.job_id}` running...", flush=True)
    row_iter = query_job.result(timeout=180, page_size=10000)
    mb_processed = (query_job.total_bytes_processed or 0) / (1024 * 1024)
    total_rows = row_iter.total_rows or 0
    print(
        f"      Query finished in {time.time() - q_started:.1f}s "
        f"({mb_processed:.1f} MB processed, {total_rows:,} trajectory rows ready). Streaming rows...",
        flush=True,
    )

    records: list[dict[str, Any]] = []
    for idx, row in enumerate(row_iter, start=1):
        records.append(dict(row.items()))
        if idx % 15000 == 0:
            print(f"      Downloaded {idx:,} / {total_rows:,} rows...", flush=True)

    if len(records) < 60:
        print(
            f"WARNING: Only {len(records)} trajectory pairs found in `{dataset_ref}` so far.\n"
            "Ensure `transform_silver_elt` has materialized observations into `silver_stop_arrivals`,\n"
            "or let `collect_arrivals` accumulate more trips before publishing a production shadow model.",
            flush=True,
        )
        if args.eval_feedback:
            fb_only = eta_shadow.sync_and_evaluate_rider_feedback(
                bq_client=bq_client, fs_client=fs_client
            )
            print(f"[feedback] Synced Firestore arrival_accuracy docs: {fb_only}", flush=True)
        return 0

    train_recs, val_recs, test_recs = eta_model.chronological_split_by_date(records)
    print(
        f"[2/4] Chronological split ready: train={len(train_recs):,}, val={len(val_recs):,}, test={len(test_recs):,}. "
        f"Fitting GBDT ({args.n_estimators} max trees, depth={args.max_depth})...",
        flush=True,
    )

    def _on_progress(done_trees: int, total_trees: int, val_loss: float | None) -> None:
        v_str = f" | val_huber={val_loss:.2f}" if val_loss is not None else ""
        print(f"      Boosting tree {done_trees}/{total_trees}{v_str}...", flush=True)

    fit_started = time.time()
    model = eta_model.GBDTResidualModel(
        model_version=model_version,
        n_estimators=args.n_estimators,
        learning_rate=args.learning_rate,
        max_depth=args.max_depth,
    )
    model.fit(train_recs, val_records=val_recs, progress_fn=_on_progress)
    print(
        f"      Fitted `{model.model_version}` ({len(model.trees)} trees, base_score={model.base_score:+.1f}s) "
        f"in {time.time() - fit_started:.1f}s.",
        flush=True,
    )

    test_slices = eta_model.evaluate_eta_predictions(model, test_recs, split_name="test")
    print_backtest_table(test_slices, f"LIVE OUT-OF-SAMPLE BACKTEST ({model.model_version})")

    print("\n=== TOP GAIN FEATURE IMPORTANCES ===", flush=True)
    for fname, gain in list(model.feature_importances().items())[:10]:
        print(f"  {fname:<32} {gain*100:5.1f}%", flush=True)

    written = persist_backtest_metrics_bq(bq_client, dataset_ref, model.model_version, test_slices)
    print(
        f"\n[3/4] Recorded {written} backtest rows into `{dataset_ref}.{elt_pipeline.GOLD_ETA_BACKTEST_TABLE}`.",
        flush=True,
    )

    if args.save_model:
        save_model_local(model, args.save_model)

    overall_test = next(
        (s for s in test_slices if s.route_id == "ALL" and s.horizon_minutes_bucket == 0),
        None,
    )
    if args.publish_shadow and overall_test is not None:
        beats_oba = overall_test.gbdt_mae_seconds < overall_test.oba_mae_seconds
        if beats_oba or args.force_publish:
            collector.ensure_bronze_infrastructure(bq_client, storage_client)
            pub = eta_shadow.publish_shadow_model(
                model,
                project_id=args.project,
                backtest_summary=overall_test.to_bq_row(
                    model.model_version, datetime.now(timezone.utc).isoformat()
                ),
                storage_client=storage_client,
                fs_client=fs_client,
                activate=True,
            )
            print(f"[4/4] Activated shadow model in GCS + Firestore `eta_models/active`: {pub}", flush=True)
        else:
            print(
                f"[4/4] Skipping shadow activation: test GBDT MAE ({overall_test.gbdt_mae_seconds:.1f}s) "
                f"did not beat OBA MAE ({overall_test.oba_mae_seconds:.1f}s). Pass --force-publish to override.",
                flush=True,
            )

    if args.eval_feedback:
        print("[+] Syncing & scoring Firestore `arrival_accuracy` Watched-Train feedback...", flush=True)
        fb_res = eta_shadow.sync_and_evaluate_rider_feedback(
            bq_client=bq_client,
            fs_client=fs_client,
            model=model,
            lookback_days=args.days,
        )
        print(f"    Rider Watched-Train Feedback Evaluation: {json.dumps(fb_res, indent=2)}", flush=True)

    if args.run_bqml:
        print("[+] Running native BigQuery ML `BOOSTED_TREE_REGRESSOR` training job...", flush=True)
        bq_client.query(bqml_sql, location=collector.DATASET_LOCATION).result()
        print(f"    BigQuery ML model `{dataset_ref}.bqml_eta_residual_gbdt` updated.", flush=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
