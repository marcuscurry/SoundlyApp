import io
import sys
import types
import unittest
import zipfile

try:
    import requests  # noqa: F401
except ImportError:
    sys.modules["requests"] = types.SimpleNamespace(get=None, RequestException=Exception)

import elt_pipeline
import gtfs_static


def _make_gtfs_zip_bytes(include_orphan_trip: bool = False) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(
            "routes.txt",
            "route_id,route_short_name,route_long_name,route_type\n"
            "100479,1 Line,Lynnwood - Federal Way,0\n"
            "2LINE,2 Line,South Bellevue - Redmond,0\n",
        )
        zf.writestr(
            "stops.txt",
            "stop_id,stop_name,stop_lat,stop_lon,parent_station,platform_code\n"
            "990003,Westlake Station,47.6113,-122.3375,STN_WESTLAKE,SB\n"
            "990004,Westlake Station,47.6114,-122.3374,STN_WESTLAKE,NB\n",
        )
        trips_csv = (
            "route_id,service_id,trip_id,trip_headsign,direction_id,shape_id\n"
            "100479,WEEKDAY,T100,Lynnwood City Center,1,SHP1\n"
        )
        if include_orphan_trip:
            trips_csv += "MISSING_ROUTE,WEEKDAY,T999,Nowhere,0,SHP9\n"
        zf.writestr("trips.txt", trips_csv)
        zf.writestr(
            "stop_times.txt",
            "trip_id,arrival_time,departure_time,stop_id,stop_sequence,stop_headsign\n"
            "T100,08:15:00,08:15:30,990004,5,\n"
            "T100,25:05:00,25:05:30,990003,6,Late Night\n",
        )
        zf.writestr(
            "calendar.txt",
            "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\n"
            "WEEKDAY,1,1,1,1,1,0,0,20260901,20270331\n",
        )
        zf.writestr(
            "calendar_dates.txt",
            "service_id,date,exception_type\n"
            "WEEKDAY,20261225,2\n",
        )
    return buf.getvalue()


class GtfsStaticAndEltTests(unittest.TestCase):
    def test_oba_prefix_normalization(self):
        self.assertEqual(gtfs_static.to_oba_id("990003"), "40_990003")
        self.assertEqual(gtfs_static.to_oba_id("40_990003"), "40_990003")
        self.assertIsNone(gtfs_static.to_oba_id(""))
        self.assertIsNone(gtfs_static.to_oba_id(None))

    def test_post_midnight_hms_parsing(self):
        self.assertEqual(gtfs_static.parse_gtfs_hms_to_seconds("08:15:00"), 29700)
        self.assertEqual(gtfs_static.parse_gtfs_hms_to_seconds("25:05:00"), 90300)

    def test_valid_gtfs_zip_normalizes_agency_ids_and_passes_integrity(self):
        parsed = gtfs_static.parse_gtfs_zip_bytes(_make_gtfs_zip_bytes(), "st_rail_test")
        routes = parsed[gtfs_static.ROUTES_TABLE]
        stops = parsed[gtfs_static.STOPS_TABLE]
        stop_times = parsed[gtfs_static.STOP_TIMES_TABLE]

        self.assertEqual({r["route_id"] for r in routes}, {"40_100479", "40_2LINE"})
        self.assertEqual({s["stop_id"] for s in stops}, {"40_990003", "40_990004"})
        self.assertEqual(stop_times[1]["arrival_offset_sec"], 90300)
        self.assertEqual(stop_times[1]["trip_id"], "40_T100")

    def test_corrupt_gtfs_zip_rejected_by_referential_integrity_guard(self):
        with self.assertRaises(ValueError) as ctx:
            gtfs_static.parse_gtfs_zip_bytes(
                _make_gtfs_zip_bytes(include_orphan_trip=True), "st_rail_bad"
            )
        self.assertIn("missing routes", str(ctx.exception))

    def test_silver_and_gold_sql_wrap_mutations_in_acid_transactions(self):
        silver_sql = elt_pipeline.build_silver_transaction_sql(
            "soundly-prod-515523.soundly_transit_usw1", lookback_days=1
        )
        gold_sql = elt_pipeline.build_gold_transaction_sql(
            "soundly-prod-515523.soundly_transit_usw1"
        )
        self.assertIn("BEGIN TRANSACTION;", silver_sql)
        self.assertIn("ASSERT (", silver_sql)
        self.assertIn("COMMIT TRANSACTION;", silver_sql)
        self.assertIn("BEGIN TRANSACTION;", gold_sql)
        self.assertIn("COMMIT TRANSACTION;", gold_sql)


if __name__ == "__main__":
    unittest.main()
