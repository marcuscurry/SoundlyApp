#!/usr/bin/env python3
"""Provision Soundly's `us-west1` Transit Lakehouse & Backfill Legacy `US` Data.

Usage:
  # Offline validation (no GCP network calls):
  ./functions/soundly_venv/bin/python scripts/provision_transit_elt.py --dry-run

  # Live provisioning + legacy US -> us-west1 backfill + initial GTFS & L3 seed:
  ./functions/soundly_venv/bin/python scripts/provision_transit_elt.py \
      --project soundly-prod-515523 \
      --backfill-legacy \
      --sync-gtfs \
      --export-fallback
"""

from __future__ import annotations

import argparse
import io
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parents[1]
FUNCTIONS_DIR = ROOT_DIR / "functions"
sys.path.insert(0, str(FUNCTIONS_DIR))

import collector  # noqa: E402
import elt_pipeline  # noqa: E402
import gtfs_static  # noqa: E402


def backfill_legacy_us_to_usw1(
    bq_client,
    legacy_dataset: str = "soundly_transit",
    legacy_table: str = "arrival_observations",
) -> int:
    """Copy existing rows from `US` `soundly_transit.arrival_observations` into `us-west1` Silver."""
    from google.api_core import exceptions as gcp_exceptions
    from google.cloud import bigquery

    project_id = bq_client.project
    source_ref = f"{project_id}.{legacy_dataset}.{legacy_table}"
    target_dataset_ref = f"{project_id}.{collector.DATASET_ID}"
    target_obs_ref = f"{target_dataset_ref}.{elt_pipeline.SILVER_OBS_TABLE}"

    try:
        bq_client.get_table(source_ref)
    except gcp_exceptions.NotFound:
        print(f"[backfill] Legacy table `{source_ref}` not found; skipping backfill.")
        return 0

    print(f"[backfill] Reading historical rows from `{source_ref}` (location=US)...")
    read_sql = f"SELECT * FROM `{source_ref}`"
    legacy_rows = list(bq_client.query(read_sql, location="US"))
    if not legacy_rows:
        print("[backfill] Legacy table is empty; 0 rows to migrate.")
        return 0

    # Stage into a temp/staging table in us-west1 via atomic NDJSON Load Job, then MERGE idempotently.
    staging_table_id = f"{target_dataset_ref}._legacy_backfill_staging"
    buf = io.BytesIO()
    count = 0
    for r in legacy_rows:
        observed_iso = r["observed_at"].isoformat() if r["observed_at"] else None
        service_date_iso = r["service_date"].isoformat() if r["service_date"] else None
        if not observed_iso or not service_date_iso:
            continue
        record = {
            "service_date": service_date_iso,
            "observed_at": observed_iso,
            "batch_id": f"legacy_backfill_{service_date_iso}",
            "route_id": r["route_id"],
            "route_name": r["route_name"],
            "trip_id": r["trip_id"],
            "direction_id": r["direction_id"],
            "headsign": r["headsign"],
            "vehicle_id": r["vehicle_id"],
            "stop_id": r["stop_id"],
            "stop_name": r["stop_name"],
            "scheduled_arrival": r["scheduled_arrival"].isoformat() if r["scheduled_arrival"] else None,
            "predicted_arrival": r["predicted_arrival"].isoformat() if r["predicted_arrival"] else None,
            "schedule_deviation_seconds": r["schedule_deviation_seconds"],
            "next_stop_offset_seconds": r["next_stop_offset_seconds"],
            "phase": None,
            "lat": r["lat"],
            "lon": r["lon"],
            "vehicle_updated_at": r["vehicle_updated_at"].isoformat() if r["vehicle_updated_at"] else None,
            "closest_stop_id": None,
            "closest_stop_offset_seconds": None,
            "track_lat": None,
            "track_lon": None,
            "track_location_updated_at": None,
            "distance_along_trip_meters": None,
        }
        buf.write((json.dumps(record, separators=(",", ":")) + "\n").encode("utf-8"))
        count += 1

    buf.seek(0)
    load_cfg = bigquery.LoadJobConfig(
        source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
        write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
        schema=[
            bigquery.SchemaField(n, k, mode=m) for n, k, m in elt_pipeline.SILVER_OBS_SCHEMA
        ],
    )
    bq_client.load_table_from_file(
        buf,
        staging_table_id,
        location=collector.DATASET_LOCATION,
        job_config=load_cfg,
    ).result()

    merge_sql = f"""
    BEGIN TRANSACTION;

    MERGE `{target_obs_ref}` T
    USING (
      SELECT * FROM `{staging_table_id}`
      QUALIFY ROW_NUMBER() OVER (PARTITION BY service_date, trip_id, observed_at ORDER BY observed_at DESC) = 1
    ) S
    ON T.service_date = S.service_date
       AND T.trip_id = S.trip_id
       AND T.observed_at = S.observed_at
    WHEN NOT MATCHED THEN
      INSERT ROW;

    COMMIT TRANSACTION;
    """
    bq_client.query(merge_sql, location=collector.DATASET_LOCATION).result()
    bq_client.delete_table(staging_table_id, not_found_ok=True)

    # Materialize `silver_stop_arrivals` over the full 90-day window so backfilled trips appear immediately.
    elt_pipeline.run_silver_elt(lookback_days=90, bq_client=bq_client)
    print(
        f"[backfill] Successfully merged {count} historical observations into `{target_obs_ref}` "
        f"(legacy `{source_ref}` preserved untouched)."
    )
    return count


def main() -> int:
    parser = argparse.ArgumentParser(description="Provision Soundly us-west1 Transit ELT Backend")
    parser.add_argument("--project", default="soundly-prod-515523", help="GCP project ID")
    parser.add_argument("--dry-run", action="store_true", help="Validate schemas & SQL offline only")
    parser.add_argument(
        "--backfill-legacy",
        action="store_true",
        help="Copy existing rows from US `soundly_transit.arrival_observations` into `us-west1`",
    )
    parser.add_argument(
        "--sync-gtfs",
        action="store_true",
        help="Download Sound Transit static GTFS .zip and activate initial version in BigQuery",
    )
    parser.add_argument(
        "--export-fallback",
        action="store_true",
        help="Export next-36h static GTFS schedules into Firestore `schedule_fallback/{stopId}`",
    )
    parser.add_argument(
        "--run-gold",
        action="store_true",
        help="Run initial Gold analytics mart transaction over migrated Silver data",
    )
    args = parser.parse_args()

    dataset_ref = f"{args.project}.{collector.DATASET_ID}"
    silver_sql = elt_pipeline.build_silver_transaction_sql(dataset_ref, lookback_days=1)
    gold_sql = elt_pipeline.build_gold_transaction_sql(dataset_ref)

    if args.dry_run:
        print("=== DRY RUN VALIDATION ===")
        print(f"Project:        {args.project}")
        print(f"Region:         {collector.GCP_REGION}")
        print(f"Bronze Bucket:  gs://{collector.bronze_bucket_name(args.project)}")
        print(f"BQ Dataset:     {dataset_ref} (location={collector.DATASET_LOCATION})")
        print(f"Routes Polled:  {collector.configured_route_ids()}")
        print(f"Silver SQL len: {len(silver_sql)} chars (BEGIN...COMMIT verified)")
        print(f"Gold SQL len:   {len(gold_sql)} chars (BEGIN...COMMIT verified)")
        assert "BEGIN TRANSACTION;" in silver_sql and "COMMIT TRANSACTION;" in silver_sql
        assert "BEGIN TRANSACTION;" in gold_sql and "COMMIT TRANSACTION;" in gold_sql
        print("Dry-run checks passed.")
        return 0

    from google.auth import exceptions as auth_exceptions
    from google.cloud import bigquery, firestore, storage

    started = datetime.now(timezone.utc)
    try:
        bq_client = bigquery.Client(project=args.project, location=collector.DATASET_LOCATION)
        storage_client = storage.Client(project=args.project)
    except auth_exceptions.DefaultCredentialsError:
        print(
            "ERROR: Google Cloud Application Default Credentials (ADC) are not configured on this Mac.\n"
            "(`firebase login` only authenticates the Firebase CLI, not Python `google-cloud-*` SDKs.)\n\n"
            "Fix with Homebrew:\n"
            "  brew install --cask gcloud-cli\n"
            "  gcloud auth application-default login\n"
            "  gcloud auth application-default set-quota-project soundly-prod-515523\n",
            file=sys.stderr,
        )
        return 1

    print(f"[1/4] Provisioning GCS Bronze bucket & BigQuery Bronze in `{collector.GCP_REGION}`...")
    bucket_name, bronze_table_ref = collector.ensure_bronze_infrastructure(bq_client, storage_client)
    print(f"      Ready: gs://{bucket_name} & {bronze_table_ref}")

    print(f"[2/4] Provisioning GTFS, Silver, Gold tables & `stop_arrivals` view in `{dataset_ref}`...")
    gtfs_static.ensure_gtfs_tables(bq_client, dataset_ref)
    elt_pipeline.ensure_silver_and_gold_objects(bq_client)
    print("      Ready: All Medallion schemas verified.")

    if args.backfill_legacy:
        print("[3/4] Running US -> us-west1 historical backfill...")
        backfill_legacy_us_to_usw1(bq_client)
    else:
        print("[3/4] Skipping legacy backfill (pass --backfill-legacy to run).")

    if args.sync_gtfs:
        print("[4/4] Syncing Sound Transit static GTFS schedule...")
        res = gtfs_static.sync_static_gtfs_once(bq_client=bq_client, storage_client=storage_client)
        print(f"      GTFS status: {res}")
    else:
        print("[4/4] Skipping initial GTFS download (pass --sync-gtfs to run).")

    if args.run_gold:
        print("[+] Running initial Gold analytics mart transaction...")
        gold_sql = elt_pipeline.build_gold_transaction_sql(dataset_ref)
        bq_client.query(gold_sql, location=collector.DATASET_LOCATION).result()
        print("    Gold marts populated (`gold_station_reliability_hourly`, `gold_prediction_accuracy_horizon`, `gold_daily_system_health`).")

    if args.export_fallback:
        print("[+] Exporting 36h L3 static schedule fallback to Firestore...")
        fs_client = firestore.Client(project=args.project)
        stops = elt_pipeline.export_static_fallback_to_firestore(
            bq_client=bq_client, fs_client=fs_client
        )
        print(f"    Exported {stops} stops to `{elt_pipeline.FIRESTORE_FALLBACK_COLLECTION}/*`.")

    elapsed = (datetime.now(timezone.utc) - started).total_seconds()
    print(f"Done in {elapsed:.2f}s.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
