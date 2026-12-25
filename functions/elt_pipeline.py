"""ACID Silver & Gold ELT Pipeline + L3 Static Schedule Fallback Exporter (`us-west1`).

Executes multi-statement BigQuery transactions (`BEGIN TRANSACTION ... ASSERT ... MERGE ... COMMIT`):
1. Hourly Silver ELT (`run_silver_elt`):
   - Unnests raw JSON from `bronze_oba_raw_batches`
   - Quarantines extreme clock-skew anomalies (`>= 4h`) into `silver_quarantine_anomalies`
   - Deduplicates 1-Line / 2-Line overlapping trips into `silver_trip_observations`
   - Atomically MERGEs final station arrivals + headways into `silver_stop_arrivals`
   - Atomically MERGEs service alert lifecycles into `silver_service_alerts`
2. Nightly Gold ELT + L3 Export (`run_gold_elt_and_export_fallback`):
   - Rebuilds `gold_station_reliability_hourly`, `gold_prediction_accuracy_horizon`,
     and `gold_daily_system_health` inside a single snapshot transaction
   - Compiles the next 36 hours of active static GTFS stop-times per `stop_id` into
     Firestore `schedule_fallback/{stopId}` to power `get_arrivals` L3 AP failover.
"""

from __future__ import annotations

import time
from datetime import datetime, timedelta, timezone

import collector
import gtfs_static

SILVER_OBS_TABLE = "silver_trip_observations"
SILVER_QUARANTINE_TABLE = "silver_quarantine_anomalies"
SILVER_ARRIVALS_TABLE = "silver_stop_arrivals"
SILVER_ALERTS_TABLE = "silver_service_alerts"
SILVER_SHADOW_PREDS_TABLE = "silver_eta_shadow_predictions"
SILVER_RIDER_FEEDBACK_TABLE = "silver_rider_arrival_feedback"
COMPAT_STOP_ARRIVALS_VIEW = "stop_arrivals"

GOLD_RELIABILITY_TABLE = "gold_station_reliability_hourly"
GOLD_ACCURACY_TABLE = "gold_prediction_accuracy_horizon"
GOLD_HEALTH_TABLE = "gold_daily_system_health"
GOLD_ETA_BACKTEST_TABLE = "gold_eta_model_backtest_metrics"
GOLD_SHADOW_FEEDBACK_TABLE = "gold_eta_shadow_vs_feedback"
GOLD_SHADOW_TELEMETRY_TABLE = "gold_eta_shadow_vs_telemetry"

FIRESTORE_FALLBACK_COLLECTION = "schedule_fallback"
LONG_TERM_RETENTION_DAYS = 1095  # 3 years for compact Silver arrivals & Gold marts
MAX_PLAUSIBLE_DEVIATION_SEC = 14400  # 4 hours

SILVER_OBS_SCHEMA = [
    ("service_date", "DATE", "REQUIRED"),
    ("observed_at", "TIMESTAMP", "REQUIRED"),
    ("batch_id", "STRING", "REQUIRED"),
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
    ("phase", "STRING", "NULLABLE"),
    ("lat", "FLOAT64", "NULLABLE"),
    ("lon", "FLOAT64", "NULLABLE"),
    ("vehicle_updated_at", "TIMESTAMP", "NULLABLE"),
    ("closest_stop_id", "STRING", "NULLABLE"),
    ("closest_stop_offset_seconds", "INT64", "NULLABLE"),
    ("track_lat", "FLOAT64", "NULLABLE"),
    ("track_lon", "FLOAT64", "NULLABLE"),
    ("track_location_updated_at", "TIMESTAMP", "NULLABLE"),
    ("distance_along_trip_meters", "FLOAT64", "NULLABLE"),
]

SILVER_ARRIVALS_SCHEMA = [
    ("service_date", "DATE", "REQUIRED"),
    ("trip_id", "STRING", "REQUIRED"),
    ("stop_id", "STRING", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("route_name", "STRING", "NULLABLE"),
    ("direction_id", "STRING", "NULLABLE"),
    ("headsign", "STRING", "NULLABLE"),
    ("stop_name", "STRING", "NULLABLE"),
    ("vehicle_id", "STRING", "NULLABLE"),
    ("scheduled_arrival", "TIMESTAMP", "NULLABLE"),
    ("predicted_arrival", "TIMESTAMP", "NULLABLE"),
    ("schedule_deviation_seconds", "INT64", "NULLABLE"),
    ("first_observed_at", "TIMESTAMP", "REQUIRED"),
    ("observed_at", "TIMESTAMP", "REQUIRED"),
    ("observation_count", "INT64", "REQUIRED"),
    ("actual_headway_seconds", "INT64", "NULLABLE"),
    ("scheduled_headway_seconds", "INT64", "NULLABLE"),
]

SILVER_ALERTS_SCHEMA = [
    ("active_date", "DATE", "REQUIRED"),
    ("alert_id", "STRING", "REQUIRED"),
    ("severity", "STRING", "NULLABLE"),
    ("summary", "STRING", "NULLABLE"),
    ("description", "STRING", "NULLABLE"),
    ("affected_route_ids", "STRING", "REPEATED"),
    ("affected_stop_ids", "STRING", "REPEATED"),
    ("first_seen_at", "TIMESTAMP", "REQUIRED"),
    ("last_seen_at", "TIMESTAMP", "REQUIRED"),
]

GOLD_RELIABILITY_SCHEMA = [
    ("computed_at", "TIMESTAMP", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("route_name", "STRING", "NULLABLE"),
    ("direction_id", "STRING", "NULLABLE"),
    ("stop_id", "STRING", "REQUIRED"),
    ("stop_name", "STRING", "NULLABLE"),
    ("day_of_week", "INT64", "REQUIRED"),
    ("hour_pt", "INT64", "REQUIRED"),
    ("sample_arrivals_30d", "INT64", "REQUIRED"),
    ("on_time_rate_30d", "FLOAT64", "NULLABLE"),
    ("p50_delay_seconds_30d", "FLOAT64", "NULLABLE"),
    ("p90_delay_seconds_30d", "FLOAT64", "NULLABLE"),
    ("bunching_rate_30d", "FLOAT64", "NULLABLE"),
]

GOLD_ACCURACY_SCHEMA = [
    ("computed_at", "TIMESTAMP", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("horizon_minutes_bucket", "INT64", "REQUIRED"),
    ("sample_predictions_30d", "INT64", "REQUIRED"),
    ("mae_seconds_30d", "FLOAT64", "NULLABLE"),
    ("p50_abs_error_seconds_30d", "FLOAT64", "NULLABLE"),
    ("p90_abs_error_seconds_30d", "FLOAT64", "NULLABLE"),
]

GOLD_HEALTH_SCHEMA = [
    ("service_date", "DATE", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("observed_trips", "INT64", "REQUIRED"),
    ("observed_stop_arrivals", "INT64", "REQUIRED"),
    ("collector_active_minutes", "INT64", "REQUIRED"),
    ("collector_completeness_ratio", "FLOAT64", "REQUIRED"),
    ("distinct_alerts", "INT64", "REQUIRED"),
]

SILVER_SHADOW_PREDS_SCHEMA = [
    ("service_date", "DATE", "REQUIRED"),
    ("observed_at", "TIMESTAMP", "REQUIRED"),
    ("model_version", "STRING", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("route_name", "STRING", "NULLABLE"),
    ("trip_id", "STRING", "REQUIRED"),
    ("vehicle_id", "STRING", "NULLABLE"),
    ("stop_id", "STRING", "REQUIRED"),
    ("stops_away", "INT64", "NULLABLE"),
    ("scheduled_arrival", "TIMESTAMP", "NULLABLE"),
    ("oba_predicted_arrival", "TIMESTAMP", "REQUIRED"),
    ("empirical_predicted_arrival", "TIMESTAMP", "REQUIRED"),
    ("predicted_residual_seconds", "FLOAT64", "REQUIRED"),
    ("current_schedule_deviation_seconds", "INT64", "NULLABLE"),
    ("telemetry_age_seconds", "FLOAT64", "NULLABLE"),
    ("source", "STRING", "REQUIRED"),
]

SILVER_RIDER_FEEDBACK_SCHEMA = [
    ("service_date", "DATE", "REQUIRED"),
    ("feedback_id", "STRING", "REQUIRED"),
    ("created_at", "TIMESTAMP", "REQUIRED"),
    ("uid_hash", "STRING", "REQUIRED"),
    ("accuracy_rating", "STRING", "REQUIRED"),
    ("boarding_station_name", "STRING", "REQUIRED"),
    ("line_label", "STRING", "REQUIRED"),
    ("headsign", "STRING", "NULLABLE"),
    ("trip_id", "STRING", "NULLABLE"),
    ("vehicle_id", "STRING", "NULLABLE"),
    ("scheduled_arrival", "TIMESTAMP", "NULLABLE"),
    ("oba_predicted_arrival", "TIMESTAMP", "NULLABLE"),
    ("app_expected_arrival", "TIMESTAMP", "NULLABLE"),
    ("prompted_at", "TIMESTAMP", "NULLABLE"),
    ("is_realtime_predicted", "BOOL", "NULLABLE"),
    ("environment", "STRING", "NULLABLE"),
]

GOLD_ETA_BACKTEST_SCHEMA = [
    ("evaluated_at", "TIMESTAMP", "REQUIRED"),
    ("model_version", "STRING", "REQUIRED"),
    ("split_name", "STRING", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("horizon_minutes_bucket", "INT64", "REQUIRED"),
    ("sample_count", "INT64", "REQUIRED"),
    ("oba_mae_seconds", "FLOAT64", "REQUIRED"),
    ("gbdt_mae_seconds", "FLOAT64", "REQUIRED"),
    ("mae_improvement_pct", "FLOAT64", "REQUIRED"),
    ("oba_p50_abs_error_seconds", "FLOAT64", "REQUIRED"),
    ("gbdt_p50_abs_error_seconds", "FLOAT64", "REQUIRED"),
    ("oba_p90_abs_error_seconds", "FLOAT64", "REQUIRED"),
    ("gbdt_p90_abs_error_seconds", "FLOAT64", "REQUIRED"),
    ("oba_within_60s_rate", "FLOAT64", "REQUIRED"),
    ("gbdt_within_60s_rate", "FLOAT64", "REQUIRED"),
    ("oba_optimistic_early_rate", "FLOAT64", "REQUIRED"),
    ("gbdt_optimistic_early_rate", "FLOAT64", "REQUIRED"),
]

GOLD_SHADOW_FEEDBACK_SCHEMA = [
    ("evaluated_at", "TIMESTAMP", "REQUIRED"),
    ("feedback_id", "STRING", "REQUIRED"),
    ("service_date", "DATE", "REQUIRED"),
    ("model_version", "STRING", "REQUIRED"),
    ("boarding_station_name", "STRING", "REQUIRED"),
    ("line_label", "STRING", "REQUIRED"),
    ("trip_id", "STRING", "NULLABLE"),
    ("accuracy_rating", "STRING", "REQUIRED"),
    ("oba_predicted_arrival", "TIMESTAMP", "NULLABLE"),
    ("empirical_predicted_arrival", "TIMESTAMP", "NULLABLE"),
    ("realized_stop_arrival", "TIMESTAMP", "NULLABLE"),
    ("predicted_residual_seconds", "FLOAT64", "NULLABLE"),
    ("realized_oba_error_seconds", "FLOAT64", "NULLABLE"),
    ("realized_empirical_error_seconds", "FLOAT64", "NULLABLE"),
    ("agrees_with_rider_direction", "BOOL", "NULLABLE"),
]

GOLD_SHADOW_TELEMETRY_SCHEMA = [
    ("computed_at", "TIMESTAMP", "REQUIRED"),
    ("model_version", "STRING", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("horizon_minutes_bucket", "INT64", "REQUIRED"),
    ("sample_predictions_30d", "INT64", "REQUIRED"),
    ("oba_mae_seconds_30d", "FLOAT64", "NULLABLE"),
    ("empirical_mae_seconds_30d", "FLOAT64", "NULLABLE"),
    ("mae_improvement_pct_30d", "FLOAT64", "NULLABLE"),
    ("oba_p90_abs_error_seconds_30d", "FLOAT64", "NULLABLE"),
    ("empirical_p90_abs_error_seconds_30d", "FLOAT64", "NULLABLE"),
    ("oba_within_60s_rate_30d", "FLOAT64", "NULLABLE"),
    ("empirical_within_60s_rate_30d", "FLOAT64", "NULLABLE"),
    ("oba_optimistic_early_rate_30d", "FLOAT64", "NULLABLE"),
    ("empirical_optimistic_early_rate_30d", "FLOAT64", "NULLABLE"),
]


def _append_missing_nullable_columns(bq_client, table_ref: str, schema_tuples: list[tuple[str, str, str]]) -> None:
    """Idempotently append newly introduced NULLABLE columns to an existing BigQuery table."""
    from google.cloud import bigquery

    try:
        existing = bq_client.get_table(table_ref)
    except Exception:
        return
    existing_cols = getattr(existing, "schema", None)
    if not isinstance(existing_cols, (list, tuple)):
        return
    present = {field.name for field in existing_cols}
    additions = [
        bigquery.SchemaField(name, kind, mode=mode)
        for name, kind, mode in schema_tuples
        if name not in present and mode == "NULLABLE"
    ]
    if additions:
        existing.schema = list(existing_cols) + additions
        bq_client.update_table(existing, ["schema"])


def ensure_silver_and_gold_objects(bq_client) -> str:
    """Create idempotent Silver/Gold partitioned tables and compatibility `stop_arrivals` view."""
    from google.cloud import bigquery

    dataset_ref = f"{bq_client.project}.{collector.DATASET_ID}"
    dataset = bigquery.Dataset(dataset_ref)
    dataset.location = collector.DATASET_LOCATION
    bq_client.create_dataset(dataset, exists_ok=True)

    partitioned_defs = [
        (
            SILVER_OBS_TABLE,
            SILVER_OBS_SCHEMA,
            "service_date",
            collector.BRONZE_RETENTION_DAYS,
            ["route_id", "stop_id", "trip_id"],
        ),
        (
            SILVER_QUARANTINE_TABLE,
            SILVER_OBS_SCHEMA,
            "service_date",
            collector.BRONZE_RETENTION_DAYS,
            ["route_id", "trip_id"],
        ),
        (
            SILVER_ARRIVALS_TABLE,
            SILVER_ARRIVALS_SCHEMA,
            "service_date",
            LONG_TERM_RETENTION_DAYS,
            ["route_id", "stop_id"],
        ),
        (
            SILVER_ALERTS_TABLE,
            SILVER_ALERTS_SCHEMA,
            "active_date",
            LONG_TERM_RETENTION_DAYS,
            ["alert_id"],
        ),
        (
            GOLD_HEALTH_TABLE,
            GOLD_HEALTH_SCHEMA,
            "service_date",
            LONG_TERM_RETENTION_DAYS,
            ["route_id"],
        ),
        (
            SILVER_SHADOW_PREDS_TABLE,
            SILVER_SHADOW_PREDS_SCHEMA,
            "service_date",
            collector.BRONZE_RETENTION_DAYS,
            ["route_id", "stop_id", "model_version"],
        ),
        (
            SILVER_RIDER_FEEDBACK_TABLE,
            SILVER_RIDER_FEEDBACK_SCHEMA,
            "service_date",
            LONG_TERM_RETENTION_DAYS,
            ["line_label", "boarding_station_name"],
        ),
    ]

    for name, schema_tuples, part_col, exp_days, cluster_cols in partitioned_defs:
        table_ref = f"{dataset_ref}.{name}"
        table = bigquery.Table(
            table_ref,
            schema=[bigquery.SchemaField(n, k, mode=m) for n, k, m in schema_tuples],
        )
        table.time_partitioning = bigquery.TimePartitioning(
            type_=bigquery.TimePartitioningType.DAY,
            field=part_col,
            expiration_ms=exp_days * 24 * 60 * 60 * 1000,
        )
        table.clustering_fields = cluster_cols
        bq_client.create_table(table, exists_ok=True)
        _append_missing_nullable_columns(bq_client, table_ref, schema_tuples)

    unpartitioned_gold = [
        (GOLD_RELIABILITY_TABLE, GOLD_RELIABILITY_SCHEMA, ["route_id", "stop_id", "hour_pt"]),
        (GOLD_ACCURACY_TABLE, GOLD_ACCURACY_SCHEMA, ["route_id", "horizon_minutes_bucket"]),
        (GOLD_ETA_BACKTEST_TABLE, GOLD_ETA_BACKTEST_SCHEMA, ["model_version", "route_id", "horizon_minutes_bucket"]),
        (GOLD_SHADOW_FEEDBACK_TABLE, GOLD_SHADOW_FEEDBACK_SCHEMA, ["model_version", "line_label", "accuracy_rating"]),
        (GOLD_SHADOW_TELEMETRY_TABLE, GOLD_SHADOW_TELEMETRY_SCHEMA, ["model_version", "route_id", "horizon_minutes_bucket"]),
    ]
    for name, schema_tuples, cluster_cols in unpartitioned_gold:
        table = bigquery.Table(
            f"{dataset_ref}.{name}",
            schema=[bigquery.SchemaField(n, k, mode=m) for n, k, m in schema_tuples],
        )
        table.clustering_fields = cluster_cols
        bq_client.create_table(table, exists_ok=True)

    # Backward-compatible `stop_arrivals` view matching Stage 1e verification queries.
    compat_view = bigquery.Table(f"{dataset_ref}.{COMPAT_STOP_ARRIVALS_VIEW}")
    compat_view.view_query = f"""
        SELECT
          service_date,
          observed_at,
          route_id,
          route_name,
          trip_id,
          direction_id,
          headsign,
          vehicle_id,
          stop_id,
          stop_name,
          scheduled_arrival,
          predicted_arrival,
          schedule_deviation_seconds,
          actual_headway_seconds,
          scheduled_headway_seconds
        FROM `{dataset_ref}.{SILVER_ARRIVALS_TABLE}`
    """
    bq_client.create_table(compat_view, exists_ok=True)
    return dataset_ref


def build_silver_transaction_sql(
    dataset_ref: str,
    lookback_days: int = 1,
    ingested_lookback_hours: int | None = None,
) -> str:
    """Return multi-statement BigQuery ACID SQL transforming Bronze -> Silver."""
    bronze_tbl = f"{dataset_ref}.{collector.BRONZE_RAW_TABLE_ID}"
    obs_tbl = f"{dataset_ref}.{SILVER_OBS_TABLE}"
    quar_tbl = f"{dataset_ref}.{SILVER_QUARANTINE_TABLE}"
    arr_tbl = f"{dataset_ref}.{SILVER_ARRIVALS_TABLE}"
    alerts_tbl = f"{dataset_ref}.{SILVER_ALERTS_TABLE}"
    ingested_clause = (
        f"\n        AND b.ingested_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {int(ingested_lookback_hours)} HOUR)"
        if ingested_lookback_hours is not None and int(ingested_lookback_hours) > 0
        else ""
    )

    return f"""
    DECLARE min_service_date DATE DEFAULT DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(lookback_days)} DAY);

    BEGIN TRANSACTION;

    -- 1. Extract & deduplicate active predicted trip observations from Bronze JSON.
    CREATE TEMP TABLE staged_observations AS
    WITH unpacked AS (
      SELECT
        b.batch_id,
        b.ingested_at,
        b.oba_current_time AS observed_at,
        b.queried_route_id,
        JSON_VALUE(entry, '$.tripId') AS trip_id,
        JSON_VALUE(entry, '$.status.activeTripId') AS active_trip_id,
        SAFE_CAST(JSON_VALUE(entry, '$.status.predicted') AS BOOL) AS is_predicted,
        JSON_VALUE(entry, '$.status.nextStop') AS stop_id,
        COALESCE(
          SAFE_CAST(JSON_VALUE(entry, '$.status.serviceDate') AS INT64),
          SAFE_CAST(JSON_VALUE(entry, '$.serviceDate') AS INT64)
        ) AS service_date_ms,
        SAFE_CAST(JSON_VALUE(entry, '$.status.scheduleDeviation') AS INT64) AS schedule_deviation_seconds,
        SAFE_CAST(JSON_VALUE(entry, '$.status.nextStopTimeOffset') AS INT64) AS next_stop_offset_seconds,
        JSON_VALUE(entry, '$.status.phase') AS phase,
        NULLIF(JSON_VALUE(entry, '$.status.vehicleId'), '') AS vehicle_id,
        SAFE_CAST(JSON_VALUE(entry, '$.status.position.lat') AS FLOAT64) AS lat,
        SAFE_CAST(JSON_VALUE(entry, '$.status.position.lon') AS FLOAT64) AS lon,
        SAFE_CAST(JSON_VALUE(entry, '$.status.lastUpdateTime') AS INT64) AS last_update_ms,
        NULLIF(JSON_VALUE(entry, '$.status.closestStop'), '') AS closest_stop_id,
        SAFE_CAST(JSON_VALUE(entry, '$.status.closestStopTimeOffset') AS INT64) AS closest_stop_offset_seconds,
        SAFE_CAST(JSON_VALUE(entry, '$.status.lastKnownLocation.lat') AS FLOAT64) AS track_lat,
        SAFE_CAST(JSON_VALUE(entry, '$.status.lastKnownLocation.lon') AS FLOAT64) AS track_lon,
        SAFE_CAST(JSON_VALUE(entry, '$.status.lastLocationUpdateTime') AS INT64) AS last_location_update_ms,
        SAFE_CAST(JSON_VALUE(entry, '$.status.distanceAlongTrip') AS FLOAT64) AS distance_along_trip_meters,
        (
          SELECT SAFE_CAST(JSON_VALUE(st, '$.arrivalTime') AS INT64)
          FROM UNNEST(JSON_QUERY_ARRAY(entry, '$.schedule.stopTimes')) AS st
          WHERE JSON_VALUE(st, '$.stopId') = JSON_VALUE(entry, '$.status.nextStop')
          LIMIT 1
        ) AS stop_arrival_offset_sec,
        (
          SELECT AS STRUCT
            JSON_VALUE(t, '$.routeId') AS route_id,
            JSON_VALUE(t, '$.directionId') AS direction_id,
            JSON_VALUE(t, '$.tripHeadsign') AS headsign
          FROM UNNEST(JSON_QUERY_ARRAY(b.raw_payload, '$.data.references.trips')) AS t
          WHERE JSON_VALUE(t, '$.id') = JSON_VALUE(entry, '$.tripId')
          LIMIT 1
        ) AS trip_ref,
        (
          SELECT JSON_VALUE(s, '$.name')
          FROM UNNEST(JSON_QUERY_ARRAY(b.raw_payload, '$.data.references.stops')) AS s
          WHERE JSON_VALUE(s, '$.id') = JSON_VALUE(entry, '$.status.nextStop')
          LIMIT 1
        ) AS stop_name,
        ARRAY(
          SELECT AS STRUCT
            JSON_VALUE(r, '$.id') AS id,
            JSON_VALUE(r, '$.shortName') AS short_name
          FROM UNNEST(JSON_QUERY_ARRAY(b.raw_payload, '$.data.references.routes')) AS r
        ) AS route_refs
      FROM `{bronze_tbl}` AS b,
      UNNEST(JSON_QUERY_ARRAY(b.raw_payload, '$.data.list')) AS entry
      WHERE b.service_date_pt >= min_service_date{ingested_clause}
    ),
    enriched AS (
      SELECT
        DATE(TIMESTAMP_MILLIS(service_date_ms), 'America/Los_Angeles') AS service_date,
        observed_at,
        batch_id,
        COALESCE(trip_ref.route_id, queried_route_id) AS route_id,
        (
          SELECT rr.short_name
          FROM UNNEST(route_refs) AS rr
          WHERE rr.id = COALESCE(trip_ref.route_id, queried_route_id)
          LIMIT 1
        ) AS route_name,
        trip_id,
        trip_ref.direction_id AS direction_id,
        trip_ref.headsign AS headsign,
        vehicle_id,
        stop_id,
        stop_name,
        IF(
          stop_arrival_offset_sec IS NOT NULL,
          TIMESTAMP_MILLIS(service_date_ms + stop_arrival_offset_sec * 1000),
          NULL
        ) AS scheduled_arrival,
        IF(
          stop_arrival_offset_sec IS NOT NULL AND schedule_deviation_seconds IS NOT NULL,
          TIMESTAMP_MILLIS(service_date_ms + (stop_arrival_offset_sec + schedule_deviation_seconds) * 1000),
          NULL
        ) AS predicted_arrival,
        schedule_deviation_seconds,
        next_stop_offset_seconds,
        phase,
        lat,
        lon,
        IF(last_update_ms IS NOT NULL AND last_update_ms > 0, TIMESTAMP_MILLIS(last_update_ms), NULL) AS vehicle_updated_at,
        closest_stop_id,
        closest_stop_offset_seconds,
        IF(track_lat = 0 AND track_lon = 0, NULL, track_lat) AS track_lat,
        IF(track_lat = 0 AND track_lon = 0, NULL, track_lon) AS track_lon,
        IF(
          last_location_update_ms IS NOT NULL AND last_location_update_ms > 0,
          TIMESTAMP_MILLIS(last_location_update_ms),
          NULL
        ) AS track_location_updated_at,
        distance_along_trip_meters,
        ingested_at
      FROM unpacked
      WHERE is_predicted = TRUE
        AND trip_id IS NOT NULL
        AND stop_id IS NOT NULL
        AND service_date_ms IS NOT NULL
        AND (active_trip_id IS NULL OR active_trip_id = trip_id)
    )
    SELECT * EXCEPT(ingested_at)
    FROM enriched
    QUALIFY ROW_NUMBER() OVER (
      PARTITION BY service_date, trip_id, observed_at
      ORDER BY ingested_at DESC
    ) = 1;

    -- 2. Route clock-skew anomalies (>= 4h deviation) into quarantine instead of polluting Silver.
    MERGE `{quar_tbl}` T
    USING (
      SELECT * FROM staged_observations
      WHERE ABS(COALESCE(schedule_deviation_seconds, 0)) >= {MAX_PLAUSIBLE_DEVIATION_SEC}
    ) S
    ON T.service_date = S.service_date
       AND T.trip_id = S.trip_id
       AND T.observed_at = S.observed_at
    WHEN NOT MATCHED THEN
      INSERT ROW;

    -- 3. Merge clean observations into `silver_trip_observations`.
    MERGE `{obs_tbl}` T
    USING (
      SELECT * FROM staged_observations
      WHERE ABS(COALESCE(schedule_deviation_seconds, 0)) < {MAX_PLAUSIBLE_DEVIATION_SEC}
    ) S
    ON T.service_date = S.service_date
       AND T.trip_id = S.trip_id
       AND T.observed_at = S.observed_at
    WHEN MATCHED THEN
      UPDATE SET
        stop_id = S.stop_id,
        predicted_arrival = S.predicted_arrival,
        schedule_deviation_seconds = S.schedule_deviation_seconds,
        next_stop_offset_seconds = S.next_stop_offset_seconds,
        phase = S.phase,
        lat = S.lat,
        lon = S.lon,
        vehicle_updated_at = S.vehicle_updated_at,
        closest_stop_id = COALESCE(S.closest_stop_id, T.closest_stop_id),
        closest_stop_offset_seconds = COALESCE(S.closest_stop_offset_seconds, T.closest_stop_offset_seconds),
        track_lat = COALESCE(S.track_lat, T.track_lat),
        track_lon = COALESCE(S.track_lon, T.track_lon),
        track_location_updated_at = COALESCE(S.track_location_updated_at, T.track_location_updated_at),
        distance_along_trip_meters = COALESCE(S.distance_along_trip_meters, T.distance_along_trip_meters)
    WHEN NOT MATCHED THEN
      INSERT ROW;

    -- 4. Materialize deduplicated station arrivals + actual/scheduled headways.
    CREATE TEMP TABLE staged_stop_arrivals AS
    WITH per_trip_stop AS (
      SELECT
        service_date,
        trip_id,
        stop_id,
        ARRAY_AGG(
          STRUCT(
            route_id, route_name, direction_id, headsign, stop_name, vehicle_id,
            scheduled_arrival, predicted_arrival, schedule_deviation_seconds, observed_at
          )
          ORDER BY observed_at DESC LIMIT 1
        )[OFFSET(0)] AS latest,
        MIN(observed_at) AS first_observed_at,
        COUNT(*) AS observation_count
      FROM `{obs_tbl}`
      WHERE service_date >= min_service_date
      GROUP BY service_date, trip_id, stop_id
    ),
    flattened AS (
      SELECT
        service_date,
        trip_id,
        stop_id,
        latest.route_id,
        latest.route_name,
        latest.direction_id,
        latest.headsign,
        latest.stop_name,
        latest.vehicle_id,
        latest.scheduled_arrival,
        latest.predicted_arrival,
        latest.schedule_deviation_seconds,
        first_observed_at,
        latest.observed_at,
        observation_count
      FROM per_trip_stop
    )
    SELECT
      *,
      TIMESTAMP_DIFF(
        COALESCE(predicted_arrival, observed_at),
        LAG(COALESCE(predicted_arrival, observed_at)) OVER (
          PARTITION BY service_date, route_id, stop_id
          ORDER BY COALESCE(predicted_arrival, observed_at)
        ),
        SECOND
      ) AS actual_headway_seconds,
      TIMESTAMP_DIFF(
        scheduled_arrival,
        LAG(scheduled_arrival) OVER (
          PARTITION BY service_date, route_id, stop_id
          ORDER BY scheduled_arrival
        ),
        SECOND
      ) AS scheduled_headway_seconds
    FROM flattened;

    ASSERT (
      SELECT COUNT(*) - COUNT(DISTINCT CONCAT(CAST(service_date AS STRING), '|', trip_id, '|', stop_id))
      FROM staged_stop_arrivals
    ) = 0 AS 'ACID unique-key violation on staged_stop_arrivals';

    MERGE `{arr_tbl}` T
    USING staged_stop_arrivals S
    ON T.service_date = S.service_date
       AND T.trip_id = S.trip_id
       AND T.stop_id = S.stop_id
    WHEN MATCHED THEN
      UPDATE SET
        route_id = S.route_id,
        route_name = S.route_name,
        direction_id = S.direction_id,
        headsign = S.headsign,
        stop_name = S.stop_name,
        vehicle_id = S.vehicle_id,
        scheduled_arrival = S.scheduled_arrival,
        predicted_arrival = S.predicted_arrival,
        schedule_deviation_seconds = S.schedule_deviation_seconds,
        first_observed_at = LEAST(T.first_observed_at, S.first_observed_at),
        observed_at = S.observed_at,
        observation_count = S.observation_count,
        actual_headway_seconds = S.actual_headway_seconds,
        scheduled_headway_seconds = S.scheduled_headway_seconds
    WHEN NOT MATCHED THEN
      INSERT ROW;

    -- 5. Extract & merge transit service alerts (`references.situations`).
    MERGE `{alerts_tbl}` T
    USING (
      WITH raw_alerts AS (
        SELECT
          b.service_date_pt AS active_date,
          JSON_VALUE(sit, '$.id') AS alert_id,
          JSON_VALUE(sit, '$.severity') AS severity,
          COALESCE(
            JSON_VALUE(sit, '$.summary.value'),
            JSON_VALUE(sit, '$.summary')
          ) AS summary,
          COALESCE(
            JSON_VALUE(sit, '$.description.value'),
            JSON_VALUE(sit, '$.description')
          ) AS description,
          ARRAY(
            SELECT DISTINCT JSON_VALUE(aq, '$.routeId')
            FROM UNNEST(JSON_QUERY_ARRAY(sit, '$.allAffects')) AS aq
            WHERE JSON_VALUE(aq, '$.routeId') IS NOT NULL
          ) AS affected_route_ids,
          ARRAY(
            SELECT DISTINCT JSON_VALUE(aq, '$.stopId')
            FROM UNNEST(JSON_QUERY_ARRAY(sit, '$.allAffects')) AS aq
            WHERE JSON_VALUE(aq, '$.stopId') IS NOT NULL
          ) AS affected_stop_ids,
          b.oba_current_time AS seen_at
        FROM `{bronze_tbl}` AS b,
        UNNEST(JSON_QUERY_ARRAY(b.raw_payload, '$.data.references.situations')) AS sit
        WHERE b.service_date_pt >= min_service_date{ingested_clause}
          AND JSON_VALUE(sit, '$.id') IS NOT NULL
      )
      SELECT
        active_date,
        alert_id,
        ANY_VALUE(severity) AS severity,
        ANY_VALUE(summary) AS summary,
        ANY_VALUE(description) AS description,
        ANY_VALUE(affected_route_ids) AS affected_route_ids,
        ANY_VALUE(affected_stop_ids) AS affected_stop_ids,
        MIN(seen_at) AS first_seen_at,
        MAX(seen_at) AS last_seen_at
      FROM raw_alerts
      GROUP BY active_date, alert_id
    ) S
    ON T.active_date = S.active_date AND T.alert_id = S.alert_id
    WHEN MATCHED THEN
      UPDATE SET
        severity = COALESCE(S.severity, T.severity),
        summary = COALESCE(S.summary, T.summary),
        description = COALESCE(S.description, T.description),
        affected_route_ids = S.affected_route_ids,
        affected_stop_ids = S.affected_stop_ids,
        first_seen_at = LEAST(T.first_seen_at, S.first_seen_at),
        last_seen_at = GREATEST(T.last_seen_at, S.last_seen_at)
    WHEN NOT MATCHED THEN
      INSERT (
        active_date, alert_id, severity, summary, description,
        affected_route_ids, affected_stop_ids, first_seen_at, last_seen_at
      )
      VALUES (
        S.active_date, S.alert_id, S.severity, S.summary, S.description,
        S.affected_route_ids, S.affected_stop_ids, S.first_seen_at, S.last_seen_at
      );

    COMMIT TRANSACTION;
    """


def build_gold_transaction_sql(dataset_ref: str) -> str:
    """Return multi-statement BigQuery ACID SQL rebuilding Gold analytics marts."""
    obs_tbl = f"{dataset_ref}.{SILVER_OBS_TABLE}"
    arr_tbl = f"{dataset_ref}.{SILVER_ARRIVALS_TABLE}"
    alerts_tbl = f"{dataset_ref}.{SILVER_ALERTS_TABLE}"
    rel_tbl = f"{dataset_ref}.{GOLD_RELIABILITY_TABLE}"
    acc_tbl = f"{dataset_ref}.{GOLD_ACCURACY_TABLE}"
    health_tbl = f"{dataset_ref}.{GOLD_HEALTH_TABLE}"
    shadow_preds_tbl = f"{dataset_ref}.{SILVER_SHADOW_PREDS_TABLE}"
    shadow_tel_tbl = f"{dataset_ref}.{GOLD_SHADOW_TELEMETRY_TABLE}"

    return f"""
    DECLARE cutoff_30d DATE DEFAULT DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL 30 DAY);

    BEGIN TRANSACTION;

    -- 1. Station Reliability by Route / Direction / Stop / Day-of-Week / Hour (Rolling 30d).
    TRUNCATE TABLE `{rel_tbl}`;
    INSERT INTO `{rel_tbl}`
    SELECT
      CURRENT_TIMESTAMP() AS computed_at,
      route_id,
      ANY_VALUE(route_name) AS route_name,
      direction_id,
      stop_id,
      ANY_VALUE(stop_name) AS stop_name,
      EXTRACT(DAYOFWEEK FROM DATETIME(COALESCE(predicted_arrival, observed_at), 'America/Los_Angeles')) AS day_of_week,
      EXTRACT(HOUR FROM DATETIME(COALESCE(predicted_arrival, observed_at), 'America/Los_Angeles')) AS hour_pt,
      COUNT(*) AS sample_arrivals_30d,
      AVG(IF(ABS(schedule_deviation_seconds) <= 120, 1.0, 0.0)) AS on_time_rate_30d,
      CAST(APPROX_QUANTILES(schedule_deviation_seconds, 100)[OFFSET(50)] AS FLOAT64) AS p50_delay_seconds_30d,
      CAST(APPROX_QUANTILES(schedule_deviation_seconds, 100)[OFFSET(90)] AS FLOAT64) AS p90_delay_seconds_30d,
      AVG(
        IF(
          actual_headway_seconds IS NOT NULL
          AND scheduled_headway_seconds IS NOT NULL
          AND scheduled_headway_seconds > 0
          AND actual_headway_seconds < 0.5 * scheduled_headway_seconds,
          1.0,
          0.0
        )
      ) AS bunching_rate_30d
    FROM `{arr_tbl}`
    WHERE service_date >= cutoff_30d
      AND schedule_deviation_seconds IS NOT NULL
    GROUP BY route_id, direction_id, stop_id, day_of_week, hour_pt;

    -- 2. Prediction Accuracy Horizon (20m, 15m, 10m, 5m, 2m out across multi-stop trajectories vs. final station arrival).
    TRUNCATE TABLE `{acc_tbl}`;
    INSERT INTO `{acc_tbl}`
    SELECT
      CURRENT_TIMESTAMP() AS computed_at,
      route_id,
      horizon_minutes_bucket,
      COUNT(*) AS sample_predictions_30d,
      AVG(abs_error_sec) AS mae_seconds_30d,
      CAST(APPROX_QUANTILES(abs_error_sec, 100)[OFFSET(50)] AS FLOAT64) AS p50_abs_error_seconds_30d,
      CAST(APPROX_QUANTILES(abs_error_sec, 100)[OFFSET(90)] AS FLOAT64) AS p90_abs_error_seconds_30d
    FROM (
      SELECT
        o.route_id,
        CASE
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, o.observed_at, MINUTE) BETWEEN 1 AND 3 THEN 2
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, o.observed_at, MINUTE) BETWEEN 4 AND 7 THEN 5
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, o.observed_at, MINUTE) BETWEEN 8 AND 12 THEN 10
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, o.observed_at, MINUTE) BETWEEN 13 AND 18 THEN 15
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, o.observed_at, MINUTE) BETWEEN 19 AND 25 THEN 20
          ELSE NULL
        END AS horizon_minutes_bucket,
        ABS(
          TIMESTAMP_DIFF(
            TIMESTAMP_ADD(a.scheduled_arrival, INTERVAL o.schedule_deviation_seconds SECOND),
            a.predicted_arrival,
            SECOND
          )
        ) AS abs_error_sec
      FROM `{obs_tbl}` o
      INNER JOIN `{arr_tbl}` a
        ON a.service_date = o.service_date
       AND a.trip_id = o.trip_id
      WHERE o.service_date >= cutoff_30d
        AND o.schedule_deviation_seconds IS NOT NULL
        AND a.scheduled_arrival IS NOT NULL
        AND a.predicted_arrival IS NOT NULL
        AND o.observed_at <= a.observed_at
    )
    WHERE horizon_minutes_bucket IS NOT NULL
    GROUP BY route_id, horizon_minutes_bucket;

    -- 3. Daily System & Collector Health (1320 operating mins/day = 22h Link operating window).
    MERGE `{health_tbl}` T
    USING (
      WITH daily_arr AS (
        SELECT
          service_date,
          route_id,
          COUNT(DISTINCT trip_id) AS observed_trips,
          COUNT(*) AS observed_stop_arrivals
        FROM `{arr_tbl}`
        WHERE service_date >= cutoff_30d
        GROUP BY service_date, route_id
      ),
      daily_mins AS (
        SELECT
          service_date,
          route_id,
          COUNT(DISTINCT TIMESTAMP_TRUNC(observed_at, MINUTE)) AS collector_active_minutes
        FROM `{obs_tbl}`
        WHERE service_date >= cutoff_30d
        GROUP BY service_date, route_id
      ),
      daily_alerts AS (
        SELECT
          active_date AS service_date,
          r_id AS route_id,
          COUNT(DISTINCT alert_id) AS distinct_alerts
        FROM `{alerts_tbl}`,
        UNNEST(affected_route_ids) AS r_id
        WHERE active_date >= cutoff_30d
        GROUP BY service_date, route_id
      )
      SELECT
        a.service_date,
        a.route_id,
        a.observed_trips,
        a.observed_stop_arrivals,
        COALESCE(m.collector_active_minutes, 0) AS collector_active_minutes,
        LEAST(1.0, SAFE_DIVIDE(COALESCE(m.collector_active_minutes, 0), 1320.0)) AS collector_completeness_ratio,
        COALESCE(al.distinct_alerts, 0) AS distinct_alerts
      FROM daily_arr a
      LEFT JOIN daily_mins m
        ON m.service_date = a.service_date AND m.route_id = a.route_id
      LEFT JOIN daily_alerts al
        ON al.service_date = a.service_date AND al.route_id = a.route_id
    ) S
    ON T.service_date = S.service_date AND T.route_id = S.route_id
    WHEN MATCHED THEN
      UPDATE SET
        observed_trips = S.observed_trips,
        observed_stop_arrivals = S.observed_stop_arrivals,
        collector_active_minutes = S.collector_active_minutes,
        collector_completeness_ratio = S.collector_completeness_ratio,
        distinct_alerts = S.distinct_alerts
    WHEN NOT MATCHED THEN
      INSERT ROW;

    -- 4. Live Shadow Empirical ETA Scorecard vs. Realized Station Arrivals (Rolling 30d).
    TRUNCATE TABLE `{shadow_tel_tbl}`;
    INSERT INTO `{shadow_tel_tbl}`
    WITH joined AS (
      SELECT
        s.model_version,
        s.route_id,
        CASE
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 1 AND 3 THEN 2
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 4 AND 7 THEN 5
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 8 AND 12 THEN 10
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 13 AND 18 THEN 15
          WHEN TIMESTAMP_DIFF(a.predicted_arrival, s.observed_at, MINUTE) BETWEEN 19 AND 25 THEN 20
          ELSE NULL
        END AS horizon_minutes_bucket,
        TIMESTAMP_DIFF(a.predicted_arrival, s.oba_predicted_arrival, SECOND) AS oba_lag_sec,
        TIMESTAMP_DIFF(a.predicted_arrival, s.empirical_predicted_arrival, SECOND) AS empirical_lag_sec
      FROM `{shadow_preds_tbl}` s
      INNER JOIN `{arr_tbl}` a
        ON a.service_date = s.service_date
       AND a.trip_id = s.trip_id
       AND a.stop_id = s.stop_id
      WHERE s.service_date >= cutoff_30d
        AND a.predicted_arrival IS NOT NULL
        AND s.observed_at <= a.observed_at
    )
    SELECT
      CURRENT_TIMESTAMP() AS computed_at,
      model_version,
      route_id,
      horizon_minutes_bucket,
      COUNT(*) AS sample_predictions_30d,
      AVG(ABS(oba_lag_sec)) AS oba_mae_seconds_30d,
      AVG(ABS(empirical_lag_sec)) AS empirical_mae_seconds_30d,
      SAFE_DIVIDE(
        AVG(ABS(oba_lag_sec)) - AVG(ABS(empirical_lag_sec)),
        NULLIF(AVG(ABS(oba_lag_sec)), 0)
      ) * 100.0 AS mae_improvement_pct_30d,
      CAST(APPROX_QUANTILES(ABS(oba_lag_sec), 100)[OFFSET(90)] AS FLOAT64) AS oba_p90_abs_error_seconds_30d,
      CAST(APPROX_QUANTILES(ABS(empirical_lag_sec), 100)[OFFSET(90)] AS FLOAT64) AS empirical_p90_abs_error_seconds_30d,
      AVG(IF(ABS(oba_lag_sec) <= 60, 1.0, 0.0)) AS oba_within_60s_rate_30d,
      AVG(IF(ABS(empirical_lag_sec) <= 60, 1.0, 0.0)) AS empirical_within_60s_rate_30d,
      AVG(IF(oba_lag_sec > 45, 1.0, 0.0)) AS oba_optimistic_early_rate_30d,
      AVG(IF(empirical_lag_sec > 45, 1.0, 0.0)) AS empirical_optimistic_early_rate_30d
    FROM joined
    WHERE horizon_minutes_bucket IS NOT NULL
    GROUP BY model_version, route_id, horizon_minutes_bucket;

    COMMIT TRANSACTION;
    """


def export_static_fallback_to_firestore(bq_client=None, fs_client=None) -> int:
    """Compile next-36h static GTFS schedule per `stop_id` into Firestore `schedule_fallback/{stopId}`."""
    from google.cloud import bigquery, firestore

    bq_client = bq_client or bigquery.Client(location=collector.DATASET_LOCATION)
    fs_client = fs_client or firestore.Client(project=bq_client.project)
    dataset_ref = f"{bq_client.project}.{collector.DATASET_ID}"
    gtfs_static.ensure_gtfs_tables(bq_client, dataset_ref)

    # Resolve active service_ids for today and tomorrow in America/Los_Angeles,
    # respecting both weekly `calendar` and holiday/weekend `calendar_dates` overrides.
    schedule_sql = f"""
    WITH current_feed AS (
      SELECT feed_version_id
      FROM `{dataset_ref}.{gtfs_static.FEED_VERSIONS_TABLE}`
      WHERE is_current = TRUE
      ORDER BY activated_at DESC
      LIMIT 1
    ),
    target_days AS (
      SELECT service_date
      FROM UNNEST([
        CURRENT_DATE('America/Los_Angeles'),
        DATE_ADD(CURRENT_DATE('America/Los_Angeles'), INTERVAL 1 DAY)
      ]) AS service_date
    ),
    base_services AS (
      SELECT
        cf.feed_version_id,
        td.service_date,
        c.service_id
      FROM current_feed cf
      CROSS JOIN target_days td
      INNER JOIN `{dataset_ref}.{gtfs_static.CALENDAR_TABLE}` c
        ON c.feed_version_id = cf.feed_version_id
       AND td.service_date BETWEEN c.start_date AND c.end_date
      WHERE
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 1 AND c.sunday) OR
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 2 AND c.monday) OR
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 3 AND c.tuesday) OR
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 4 AND c.wednesday) OR
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 5 AND c.thursday) OR
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 6 AND c.friday) OR
        (EXTRACT(DAYOFWEEK FROM td.service_date) = 7 AND c.saturday)
    ),
    added_services AS (
      SELECT cf.feed_version_id, td.service_date, cd.service_id
      FROM current_feed cf
      CROSS JOIN target_days td
      INNER JOIN `{dataset_ref}.{gtfs_static.CALENDAR_DATES_TABLE}` cd
        ON cd.feed_version_id = cf.feed_version_id
       AND cd.service_date = td.service_date
       AND cd.exception_type = 1
    ),
    removed_services AS (
      SELECT cf.feed_version_id, td.service_date, cd.service_id
      FROM current_feed cf
      CROSS JOIN target_days td
      INNER JOIN `{dataset_ref}.{gtfs_static.CALENDAR_DATES_TABLE}` cd
        ON cd.feed_version_id = cf.feed_version_id
       AND cd.service_date = td.service_date
       AND cd.exception_type = 2
    ),
    active_services AS (
      (
        SELECT * FROM base_services
        UNION DISTINCT
        SELECT * FROM added_services
      )
      EXCEPT DISTINCT
      SELECT * FROM removed_services
    ),
    upcoming_departures AS (
      SELECT
        st.stop_id,
        t.trip_id,
        COALESCE(r.route_short_name, 'Link') AS route_short_name,
        COALESCE(st.stop_headsign, t.trip_headsign, '') AS trip_headsign,
        UNIX_MILLIS(
          TIMESTAMP(DATETIME(a.service_date, TIME '00:00:00'), 'America/Los_Angeles')
        ) + st.arrival_offset_sec * 1000 AS scheduled_arrival_ms
      FROM active_services a
      INNER JOIN `{dataset_ref}.{gtfs_static.TRIPS_TABLE}` t
        ON t.feed_version_id = a.feed_version_id AND t.service_id = a.service_id
      INNER JOIN `{dataset_ref}.{gtfs_static.ROUTES_TABLE}` r
        ON r.feed_version_id = t.feed_version_id AND r.route_id = t.route_id
      INNER JOIN `{dataset_ref}.{gtfs_static.STOP_TIMES_TABLE}` st
        ON st.feed_version_id = t.feed_version_id AND st.trip_id = t.trip_id
      WHERE st.arrival_offset_sec IS NOT NULL
        AND COALESCE(r.route_type, 0) IN (0, 1, 2)
    )
    SELECT
      stop_id,
      ARRAY_AGG(
        STRUCT(trip_id, route_short_name, trip_headsign, scheduled_arrival_ms)
        ORDER BY scheduled_arrival_ms ASC
      ) AS departures
    FROM upcoming_departures
    WHERE scheduled_arrival_ms BETWEEN
      UNIX_MILLIS(TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 HOUR))
      AND UNIX_MILLIS(TIMESTAMP_ADD(CURRENT_TIMESTAMP(), INTERVAL 36 HOUR))
    GROUP BY stop_id
    """

    rows = list(bq_client.query(schedule_sql, location=collector.DATASET_LOCATION))
    if not rows:
        return 0

    now_utc = datetime.now(timezone.utc)
    ttl_expires_at = now_utc + timedelta(hours=48)
    batch = fs_client.batch()
    ops_in_batch = 0
    stops_written = 0

    for row in rows:
        doc_ref = fs_client.collection(FIRESTORE_FALLBACK_COLLECTION).document(row["stop_id"])
        departures = [
            {
                "tripId": d["trip_id"],
                "routeShortName": d["route_short_name"],
                "tripHeadsign": d["trip_headsign"],
                "scheduledArrivalTime": int(d["scheduled_arrival_ms"]),
            }
            for d in row["departures"]
        ]
        batch.set(
            doc_ref,
            {
                "stop_id": row["stop_id"],
                "generated_at_ms": int(now_utc.timestamp() * 1000),
                "ttl_expires_at": ttl_expires_at,
                "departures": departures,
            },
        )
        ops_in_batch += 1
        stops_written += 1
        if ops_in_batch >= 400:
            batch.commit()
            batch = fs_client.batch()
            ops_in_batch = 0

    if ops_in_batch > 0:
        batch.commit()

    return stops_written


def run_silver_elt(
    lookback_days: int = 1,
    ingested_lookback_hours: int | None = 3,
    bq_client=None,
) -> dict:
    """Execute hourly ACID Silver transformation in BigQuery."""
    from google.cloud import bigquery

    started = time.time()
    bq_client = bq_client or bigquery.Client(location=collector.DATASET_LOCATION)
    dataset_ref = ensure_silver_and_gold_objects(bq_client)
    sql = build_silver_transaction_sql(
        dataset_ref,
        lookback_days=lookback_days,
        ingested_lookback_hours=ingested_lookback_hours,
    )
    bq_client.query(sql, location=collector.DATASET_LOCATION).result()
    elapsed_ms = int((time.time() - started) * 1000)
    print(f"run_silver_elt success lookback_days={lookback_days} elapsed_ms={elapsed_ms}", flush=True)
    return {"status": "ok", "elapsed_ms": elapsed_ms}


def run_gold_elt_and_export_fallback(bq_client=None, fs_client=None) -> dict:
    """Execute nightly ACID Gold rebuild and export L3 static GTFS schedules to Firestore."""
    from google.cloud import bigquery

    started = time.time()
    bq_client = bq_client or bigquery.Client(location=collector.DATASET_LOCATION)
    dataset_ref = ensure_silver_and_gold_objects(bq_client)
    gold_sql = build_gold_transaction_sql(dataset_ref)
    bq_client.query(gold_sql, location=collector.DATASET_LOCATION).result()
    exported_stops = export_static_fallback_to_firestore(bq_client=bq_client, fs_client=fs_client)
    feedback_synced = 0
    try:
        import os
        import eta_shadow

        if os.environ.get("ETA_FEEDBACK_SYNC_ENABLED", "true").lower() == "true":
            fb_res = eta_shadow.sync_and_evaluate_rider_feedback(
                bq_client=bq_client,
                fs_client=fs_client,
            )
            feedback_synced = int(fb_res.get("synced_feedback", 0))
    except Exception as fb_exc:
        print(f"run_gold_elt feedback_sync_skip error={type(fb_exc).__name__}", flush=True)
    elapsed_ms = int((time.time() - started) * 1000)
    print(
        f"run_gold_elt success exported_stops={exported_stops} "
        f"feedback_synced={feedback_synced} elapsed_ms={elapsed_ms}",
        flush=True,
    )
    return {
        "status": "ok",
        "exported_stops": exported_stops,
        "feedback_synced": feedback_synced,
        "elapsed_ms": elapsed_ms,
    }
