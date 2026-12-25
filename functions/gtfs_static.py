"""Static GTFS Schedule Ingestor & Atomic ACID Version Swapper (`us-west1`).

Downloads Sound Transit's Link rail GTFS `.zip`, computes its SHA-256 digest,
skips work if that exact feed hash is already active in `silver_gtfs_feed_versions`,
archives the raw `.zip` immutably to GCS Bronze, normalizes agency-40 OneBusAway IDs,
and swaps `is_current = TRUE` inside a single BigQuery `BEGIN ... COMMIT` transaction
gated by foreign-key integrity `ASSERT` checks.
"""

from __future__ import annotations

import csv
import hashlib
import io
import json
import os
import time
import zipfile
from datetime import datetime, timezone

import requests

import collector

DEFAULT_GTFS_STATIC_URLS = (
    "https://gtfs.sound.obaweb.org/prod/40_gtfs.zip",
    "https://www.soundtransit.org/GTFS-rail/40_gtfs.zip",
)
DEFAULT_GTFS_STATIC_URL = DEFAULT_GTFS_STATIC_URLS[0]
OBA_AGENCY_PREFIX = "40_"
GTFS_TIMEOUT_SECONDS = 30

FEED_VERSIONS_TABLE = "silver_gtfs_feed_versions"
ROUTES_TABLE = "silver_gtfs_routes"
STOPS_TABLE = "silver_gtfs_stops"
TRIPS_TABLE = "silver_gtfs_trips"
STOP_TIMES_TABLE = "silver_gtfs_stop_times"
CALENDAR_TABLE = "silver_gtfs_calendar"
CALENDAR_DATES_TABLE = "silver_gtfs_calendar_dates"

FEED_VERSIONS_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("sha256", "STRING", "REQUIRED"),
    ("source_url", "STRING", "REQUIRED"),
    ("gcs_uri", "STRING", "REQUIRED"),
    ("valid_from_date", "DATE", "NULLABLE"),
    ("valid_to_date", "DATE", "NULLABLE"),
    ("route_count", "INT64", "REQUIRED"),
    ("stop_count", "INT64", "REQUIRED"),
    ("trip_count", "INT64", "REQUIRED"),
    ("stop_time_count", "INT64", "REQUIRED"),
    ("is_current", "BOOL", "REQUIRED"),
    ("activated_at", "TIMESTAMP", "REQUIRED"),
]

ROUTES_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("raw_route_id", "STRING", "REQUIRED"),
    ("route_short_name", "STRING", "NULLABLE"),
    ("route_long_name", "STRING", "NULLABLE"),
    ("route_type", "INT64", "NULLABLE"),
]

STOPS_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("stop_id", "STRING", "REQUIRED"),
    ("raw_stop_id", "STRING", "REQUIRED"),
    ("parent_station_id", "STRING", "NULLABLE"),
    ("stop_name", "STRING", "REQUIRED"),
    ("lat", "FLOAT64", "NULLABLE"),
    ("lon", "FLOAT64", "NULLABLE"),
    ("platform_code", "STRING", "NULLABLE"),
]

TRIPS_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("trip_id", "STRING", "REQUIRED"),
    ("raw_trip_id", "STRING", "REQUIRED"),
    ("route_id", "STRING", "REQUIRED"),
    ("service_id", "STRING", "REQUIRED"),
    ("direction_id", "STRING", "NULLABLE"),
    ("trip_headsign", "STRING", "NULLABLE"),
    ("shape_id", "STRING", "NULLABLE"),
]

STOP_TIMES_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("trip_id", "STRING", "REQUIRED"),
    ("stop_sequence", "INT64", "REQUIRED"),
    ("stop_id", "STRING", "REQUIRED"),
    ("arrival_offset_sec", "INT64", "NULLABLE"),
    ("departure_offset_sec", "INT64", "NULLABLE"),
    ("stop_headsign", "STRING", "NULLABLE"),
]

CALENDAR_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("service_id", "STRING", "REQUIRED"),
    ("monday", "BOOL", "REQUIRED"),
    ("tuesday", "BOOL", "REQUIRED"),
    ("wednesday", "BOOL", "REQUIRED"),
    ("thursday", "BOOL", "REQUIRED"),
    ("friday", "BOOL", "REQUIRED"),
    ("saturday", "BOOL", "REQUIRED"),
    ("sunday", "BOOL", "REQUIRED"),
    ("start_date", "DATE", "REQUIRED"),
    ("end_date", "DATE", "REQUIRED"),
]

CALENDAR_DATES_SCHEMA = [
    ("feed_version_id", "STRING", "REQUIRED"),
    ("service_id", "STRING", "REQUIRED"),
    ("service_date", "DATE", "REQUIRED"),
    ("exception_type", "INT64", "REQUIRED"),
]


def to_oba_id(raw_id: str | None, agency_prefix: str = OBA_AGENCY_PREFIX) -> str | None:
    """Normalize raw Sound Transit GTFS IDs to OneBusAway `40_<id>` format."""
    if raw_id is None:
        return None
    cleaned = raw_id.strip()
    if not cleaned:
        return None
    if cleaned.startswith(agency_prefix):
        return cleaned
    return f"{agency_prefix}{cleaned}"


def parse_gtfs_hms_to_seconds(hms: str | None) -> int | None:
    """Convert GTFS HH:MM:SS (supporting HH >= 24 for post-midnight trips) to seconds."""
    if not hms:
        return None
    cleaned = hms.strip()
    if not cleaned:
        return None
    parts = cleaned.split(":")
    if len(parts) != 3:
        raise ValueError(f"Invalid GTFS time string: {hms!r}")
    hours, minutes, seconds = int(parts[0]), int(parts[1]), int(parts[2])
    if minutes < 0 or minutes >= 60 or seconds < 0 or seconds >= 60 or hours < 0:
        raise ValueError(f"Out-of-range GTFS time string: {hms!r}")
    return hours * 3600 + minutes * 60 + seconds


def parse_gtfs_date(yyyymmdd: str | None) -> str | None:
    """Convert GTFS YYYYMMDD string to ISO YYYY-MM-DD."""
    if not yyyymmdd:
        return None
    cleaned = yyyymmdd.strip()
    if len(cleaned) != 8 or not cleaned.isdigit():
        return None
    return f"{cleaned[0:4]}-{cleaned[4:6]}-{cleaned[6:8]}"


def _read_csv_from_zip(zf: zipfile.ZipFile, filename: str) -> list[dict[str, str]]:
    if filename not in zf.namelist():
        return []
    with zf.open(filename, "r") as raw:
        text = io.TextIOWrapper(raw, encoding="utf-8-sig", newline="")
        return list(csv.DictReader(text))


def parse_gtfs_zip_bytes(zip_bytes: bytes, feed_version_id: str) -> dict[str, list[dict]]:
    """Parse a GTFS `.zip` archive into normalized Silver table row lists."""
    with zipfile.ZipFile(io.BytesIO(zip_bytes), "r") as zf:
        raw_routes = _read_csv_from_zip(zf, "routes.txt")
        raw_stops = _read_csv_from_zip(zf, "stops.txt")
        raw_trips = _read_csv_from_zip(zf, "trips.txt")
        raw_stop_times = _read_csv_from_zip(zf, "stop_times.txt")
        raw_calendar = _read_csv_from_zip(zf, "calendar.txt")
        raw_calendar_dates = _read_csv_from_zip(zf, "calendar_dates.txt")

    routes = []
    for r in raw_routes:
        raw_id = (r.get("route_id") or "").strip()
        if not raw_id:
            continue
        r_type = (r.get("route_type") or "").strip()
        routes.append({
            "feed_version_id": feed_version_id,
            "route_id": to_oba_id(raw_id),
            "raw_route_id": raw_id,
            "route_short_name": (r.get("route_short_name") or "").strip() or None,
            "route_long_name": (r.get("route_long_name") or "").strip() or None,
            "route_type": int(r_type) if r_type.isdigit() else None,
        })

    stops = []
    for s in raw_stops:
        raw_id = (s.get("stop_id") or "").strip()
        stop_name = (s.get("stop_name") or "").strip()
        if not raw_id or not stop_name:
            continue
        lat_raw = (s.get("stop_lat") or "").strip()
        lon_raw = (s.get("stop_lon") or "").strip()
        stops.append({
            "feed_version_id": feed_version_id,
            "stop_id": to_oba_id(raw_id),
            "raw_stop_id": raw_id,
            "parent_station_id": to_oba_id(s.get("parent_station")),
            "stop_name": stop_name,
            "lat": float(lat_raw) if lat_raw else None,
            "lon": float(lon_raw) if lon_raw else None,
            "platform_code": (s.get("platform_code") or "").strip() or None,
        })

    trips = []
    for t in raw_trips:
        raw_id = (t.get("trip_id") or "").strip()
        raw_route = (t.get("route_id") or "").strip()
        service_id = (t.get("service_id") or "").strip()
        if not raw_id or not raw_route or not service_id:
            continue
        trips.append({
            "feed_version_id": feed_version_id,
            "trip_id": to_oba_id(raw_id),
            "raw_trip_id": raw_id,
            "route_id": to_oba_id(raw_route),
            "service_id": service_id,
            "direction_id": (t.get("direction_id") or "").strip() or None,
            "trip_headsign": (t.get("trip_headsign") or "").strip() or None,
            "shape_id": (t.get("shape_id") or "").strip() or None,
        })

    stop_times = []
    for st in raw_stop_times:
        raw_trip = (st.get("trip_id") or "").strip()
        raw_stop = (st.get("stop_id") or "").strip()
        seq_raw = (st.get("stop_sequence") or "").strip()
        if not raw_trip or not raw_stop or not seq_raw:
            continue
        stop_times.append({
            "feed_version_id": feed_version_id,
            "trip_id": to_oba_id(raw_trip),
            "stop_sequence": int(seq_raw),
            "stop_id": to_oba_id(raw_stop),
            "arrival_offset_sec": parse_gtfs_hms_to_seconds(st.get("arrival_time")),
            "departure_offset_sec": parse_gtfs_hms_to_seconds(st.get("departure_time")),
            "stop_headsign": (st.get("stop_headsign") or "").strip() or None,
        })

    calendar = []
    for c in raw_calendar:
        service_id = (c.get("service_id") or "").strip()
        start_d = parse_gtfs_date(c.get("start_date"))
        end_d = parse_gtfs_date(c.get("end_date"))
        if not service_id or not start_d or not end_d:
            continue
        calendar.append({
            "feed_version_id": feed_version_id,
            "service_id": service_id,
            "monday": (c.get("monday") or "0").strip() == "1",
            "tuesday": (c.get("tuesday") or "0").strip() == "1",
            "wednesday": (c.get("wednesday") or "0").strip() == "1",
            "thursday": (c.get("thursday") or "0").strip() == "1",
            "friday": (c.get("friday") or "0").strip() == "1",
            "saturday": (c.get("saturday") or "0").strip() == "1",
            "sunday": (c.get("sunday") or "0").strip() == "1",
            "start_date": start_d,
            "end_date": end_d,
        })

    calendar_dates = []
    for cd in raw_calendar_dates:
        service_id = (cd.get("service_id") or "").strip()
        s_date = parse_gtfs_date(cd.get("date"))
        exc_raw = (cd.get("exception_type") or "").strip()
        if not service_id or not s_date or not exc_raw:
            continue
        calendar_dates.append({
            "feed_version_id": feed_version_id,
            "service_id": service_id,
            "service_date": s_date,
            "exception_type": int(exc_raw),
        })

    # Referential integrity pre-check in memory before touching BigQuery.
    route_ids = {r["route_id"] for r in routes}
    trip_ids = {t["trip_id"] for t in trips}
    stop_ids = {s["stop_id"] for s in stops}

    orphan_trips = [t["trip_id"] for t in trips if t["route_id"] not in route_ids]
    if orphan_trips:
        raise ValueError(f"GTFS validation failed: {len(orphan_trips)} trips reference missing routes")

    orphan_st_trips = [st["trip_id"] for st in stop_times if st["trip_id"] not in trip_ids]
    if orphan_st_trips:
        raise ValueError(
            f"GTFS validation failed: {len(orphan_st_trips)} stop_times reference missing trips"
        )

    orphan_st_stops = [st["stop_id"] for st in stop_times if st["stop_id"] not in stop_ids]
    if orphan_st_stops:
        raise ValueError(
            f"GTFS validation failed: {len(orphan_st_stops)} stop_times reference missing stops"
        )

    return {
        ROUTES_TABLE: routes,
        STOPS_TABLE: stops,
        TRIPS_TABLE: trips,
        STOP_TIMES_TABLE: stop_times,
        CALENDAR_TABLE: calendar,
        CALENDAR_DATES_TABLE: calendar_dates,
    }


def ensure_gtfs_tables(bq_client, dataset_ref: str) -> None:
    from google.cloud import bigquery

    table_defs = [
        (FEED_VERSIONS_TABLE, FEED_VERSIONS_SCHEMA, ["is_current", "feed_version_id"]),
        (ROUTES_TABLE, ROUTES_SCHEMA, ["feed_version_id", "route_id"]),
        (STOPS_TABLE, STOPS_SCHEMA, ["feed_version_id", "stop_id"]),
        (TRIPS_TABLE, TRIPS_SCHEMA, ["feed_version_id", "route_id", "trip_id"]),
        (STOP_TIMES_TABLE, STOP_TIMES_SCHEMA, ["feed_version_id", "stop_id", "trip_id"]),
        (CALENDAR_TABLE, CALENDAR_SCHEMA, ["feed_version_id", "service_id"]),
        (CALENDAR_DATES_TABLE, CALENDAR_DATES_SCHEMA, ["feed_version_id", "service_date"]),
    ]

    for table_name, schema_tuples, cluster_cols in table_defs:
        t = bigquery.Table(
            f"{dataset_ref}.{table_name}",
            schema=[bigquery.SchemaField(n, k, mode=m) for n, k, m in schema_tuples],
        )
        t.clustering_fields = cluster_cols
        bq_client.create_table(t, exists_ok=True)


def _is_sha256_already_current(bq_client, dataset_ref: str, sha256_hex: str) -> bool:
    from google.cloud import bigquery

    query = f"""
        SELECT feed_version_id
        FROM `{dataset_ref}.{FEED_VERSIONS_TABLE}`
        WHERE is_current = TRUE AND sha256 = @sha256
        LIMIT 1
    """
    job_config = bigquery.QueryJobConfig(
        query_parameters=[bigquery.ScalarQueryParameter("sha256", "STRING", sha256_hex)]
    )
    rows = list(bq_client.query(query, job_config=job_config, location=collector.DATASET_LOCATION))
    return len(rows) > 0


def _load_rows_ndjson(bq_client, table_ref: str, schema_tuples: list[tuple], rows: list[dict]) -> None:
    if not rows:
        return
    from google.cloud import bigquery

    buf = io.BytesIO()
    for row in rows:
        buf.write((json.dumps(row, separators=(",", ":")) + "\n").encode("utf-8"))
    buf.seek(0)

    job_config = bigquery.LoadJobConfig(
        source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
        write_disposition=bigquery.WriteDisposition.WRITE_APPEND,
        schema=[bigquery.SchemaField(n, k, mode=m) for n, k, m in schema_tuples],
    )
    job = bq_client.load_table_from_file(
        buf,
        table_ref,
        location=collector.DATASET_LOCATION,
        job_config=job_config,
    )
    job.result()


def sync_static_gtfs_once(
    gtfs_url: str | None = None,
    bq_client=None,
    storage_client=None,
) -> dict:
    """Download GTFS `.zip`, archive to GCS Bronze if changed, and swap active version atomically."""
    started = time.time()
    explicit_url = gtfs_url or os.environ.get("GTFS_STATIC_URL", "").strip()
    candidate_urls = (explicit_url,) if explicit_url else DEFAULT_GTFS_STATIC_URLS

    zip_bytes = None
    url = candidate_urls[0]
    last_err = None
    for candidate in candidate_urls:
        try:
            resp = requests.get(
                candidate,
                headers={"User-Agent": collector.SOUNDLY_USER_AGENT},
                timeout=GTFS_TIMEOUT_SECONDS,
            )
            resp.raise_for_status()
            zip_bytes = resp.content
            url = candidate
            break
        except requests.RequestException as exc:
            last_err = exc
            print(f"sync_static_gtfs url_fallback url={candidate} error={type(exc).__name__}", flush=True)

    if zip_bytes is None:
        raise last_err or RuntimeError("Failed to download static GTFS feed")

    sha256_hex = hashlib.sha256(zip_bytes).hexdigest()
    feed_version_id = f"st_rail_{sha256_hex[:12]}"

    from google.cloud import bigquery, storage

    bq_client = bq_client or bigquery.Client(location=collector.DATASET_LOCATION)
    storage_client = storage_client or storage.Client(project=bq_client.project)

    bucket_name, _ = collector.ensure_bronze_infrastructure(bq_client, storage_client)
    dataset_ref = f"{bq_client.project}.{collector.DATASET_ID}"
    ensure_gtfs_tables(bq_client, dataset_ref)

    if _is_sha256_already_current(bq_client, dataset_ref, sha256_hex):
        elapsed_ms = int((time.time() - started) * 1000)
        print(
            f"sync_static_gtfs unchanged feed_version_id={feed_version_id} elapsed_ms={elapsed_ms}",
            flush=True,
        )
        return {"status": "unchanged", "feed_version_id": feed_version_id}

    # 1. Archive unmodified .zip to GCS Bronze (never auto-deleted by lifecycle rules).
    object_path = f"gtfs_static/feed_sha256={sha256_hex}/google_transit.zip"
    gcs_uri = f"gs://{bucket_name}/{object_path}"
    bucket = storage_client.bucket(bucket_name)
    blob = bucket.blob(object_path)
    blob.upload_from_string(zip_bytes, content_type="application/zip")

    # 2. Parse & validate referential integrity before loading.
    parsed = parse_gtfs_zip_bytes(zip_bytes, feed_version_id)

    all_dates = (
        [c["start_date"] for c in parsed[CALENDAR_TABLE]]
        + [c["end_date"] for c in parsed[CALENDAR_TABLE]]
        + [cd["service_date"] for cd in parsed[CALENDAR_DATES_TABLE]]
    )
    valid_from = min(all_dates) if all_dates else None
    valid_to = max(all_dates) if all_dates else None

    # Clean up any partial rows from a prior aborted load of this exact feed_version_id.
    cleanup_sql = "\n".join(
        f"DELETE FROM `{dataset_ref}.{tbl}` WHERE feed_version_id = @fv;"
        for tbl in (
            ROUTES_TABLE,
            STOPS_TABLE,
            TRIPS_TABLE,
            STOP_TIMES_TABLE,
            CALENDAR_TABLE,
            CALENDAR_DATES_TABLE,
            FEED_VERSIONS_TABLE,
        )
    )
    bq_client.query(
        cleanup_sql,
        job_config=bigquery.QueryJobConfig(
            query_parameters=[bigquery.ScalarQueryParameter("fv", "STRING", feed_version_id)]
        ),
        location=collector.DATASET_LOCATION,
    ).result()

    # 3. Load versioned child tables (invisible to readers filtering `is_current = TRUE`).
    schema_map = {
        ROUTES_TABLE: ROUTES_SCHEMA,
        STOPS_TABLE: STOPS_SCHEMA,
        TRIPS_TABLE: TRIPS_SCHEMA,
        STOP_TIMES_TABLE: STOP_TIMES_SCHEMA,
        CALENDAR_TABLE: CALENDAR_SCHEMA,
        CALENDAR_DATES_TABLE: CALENDAR_DATES_SCHEMA,
    }
    for tbl, rows in parsed.items():
        _load_rows_ndjson(bq_client, f"{dataset_ref}.{tbl}", schema_map[tbl], rows)

    # 4. Atomic ACID Activation Transaction: Assert SQL foreign-key completeness & swap `is_current`.
    now_iso = datetime.now(timezone.utc).isoformat()
    swap_transaction_sql = f"""
    BEGIN TRANSACTION;

    ASSERT (
      SELECT COUNT(*)
      FROM `{dataset_ref}.{TRIPS_TABLE}` t
      LEFT JOIN `{dataset_ref}.{ROUTES_TABLE}` r
        ON r.feed_version_id = t.feed_version_id AND r.route_id = t.route_id
      WHERE t.feed_version_id = @fv AND r.route_id IS NULL
    ) = 0 AS 'ACID violation: orphan route_id in silver_gtfs_trips';

    ASSERT (
      SELECT COUNT(*)
      FROM `{dataset_ref}.{STOP_TIMES_TABLE}` st
      LEFT JOIN `{dataset_ref}.{TRIPS_TABLE}` t
        ON t.feed_version_id = st.feed_version_id AND t.trip_id = st.trip_id
      WHERE st.feed_version_id = @fv AND t.trip_id IS NULL
    ) = 0 AS 'ACID violation: orphan trip_id in silver_gtfs_stop_times';

    UPDATE `{dataset_ref}.{FEED_VERSIONS_TABLE}`
    SET is_current = FALSE
    WHERE is_current = TRUE;

    INSERT INTO `{dataset_ref}.{FEED_VERSIONS_TABLE}` (
      feed_version_id, sha256, source_url, gcs_uri,
      valid_from_date, valid_to_date,
      route_count, stop_count, trip_count, stop_time_count,
      is_current, activated_at
    )
    VALUES (
      @fv, @sha256, @source_url, @gcs_uri,
      @valid_from, @valid_to,
      @route_count, @stop_count, @trip_count, @stop_time_count,
      TRUE, @activated_at
    );

    COMMIT TRANSACTION;
    """

    tx_params = [
        bigquery.ScalarQueryParameter("fv", "STRING", feed_version_id),
        bigquery.ScalarQueryParameter("sha256", "STRING", sha256_hex),
        bigquery.ScalarQueryParameter("source_url", "STRING", url),
        bigquery.ScalarQueryParameter("gcs_uri", "STRING", gcs_uri),
        bigquery.ScalarQueryParameter("valid_from", "DATE", valid_from),
        bigquery.ScalarQueryParameter("valid_to", "DATE", valid_to),
        bigquery.ScalarQueryParameter("route_count", "INT64", len(parsed[ROUTES_TABLE])),
        bigquery.ScalarQueryParameter("stop_count", "INT64", len(parsed[STOPS_TABLE])),
        bigquery.ScalarQueryParameter("trip_count", "INT64", len(parsed[TRIPS_TABLE])),
        bigquery.ScalarQueryParameter("stop_time_count", "INT64", len(parsed[STOP_TIMES_TABLE])),
        bigquery.ScalarQueryParameter("activated_at", "TIMESTAMP", now_iso),
    ]
    bq_client.query(
        swap_transaction_sql,
        job_config=bigquery.QueryJobConfig(query_parameters=tx_params),
        location=collector.DATASET_LOCATION,
    ).result()

    elapsed_ms = int((time.time() - started) * 1000)
    print(
        f"sync_static_gtfs activated feed_version_id={feed_version_id} "
        f"trips={len(parsed[TRIPS_TABLE])} stop_times={len(parsed[STOP_TIMES_TABLE])} elapsed_ms={elapsed_ms}",
        flush=True,
    )
    return {
        "status": "activated",
        "feed_version_id": feed_version_id,
        "gcs_uri": gcs_uri,
        "trip_count": len(parsed[TRIPS_TABLE]),
        "stop_time_count": len(parsed[STOP_TIMES_TABLE]),
    }
