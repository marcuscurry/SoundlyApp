import concurrent.futures
import gzip
import json
import sys
import threading
import time
import types
import unittest
from unittest.mock import Mock, patch

try:
    import requests  # noqa: F401
except ImportError:
    sys.modules["requests"] = types.SimpleNamespace(get=Mock(), RequestException=Exception)
fake_https_fn = types.SimpleNamespace(
    Response=lambda body, status=200, headers=None: FakeResponse(body, status, headers),
    Request=object,
    on_request=lambda **kwargs: (lambda function: function),
)
fake_scheduler_fn = types.SimpleNamespace(
    on_schedule=lambda **kwargs: (lambda function: function),
    Timezone=lambda name: name,
)
fake_options = types.SimpleNamespace(
    set_global_options=lambda **kwargs: None,
    SupportedRegion=types.SimpleNamespace(US_WEST1="us-west1"),
    MemoryOption=types.SimpleNamespace(MB_512=512),
)
sys.modules.setdefault(
    "firebase_functions",
    types.SimpleNamespace(https_fn=fake_https_fn, options=fake_options, scheduler_fn=fake_scheduler_fn),
)
sys.modules.setdefault("firebase_functions.params", types.SimpleNamespace(SecretParam=lambda name: name))

import arrivals_proxy
import main


class FakeRequest:
    def __init__(self, args):
        self.args = args


class FakeResponse:
    def __init__(self, body, status=200, headers=None):
        self.body = body
        self.status = status
        self.headers = headers or {}


class FakeFirestoreDocSnap:
    def __init__(self, data):
        self._data = data

    @property
    def exists(self):
        return self._data is not None

    def to_dict(self):
        return self._data


class FakeFirestoreDocRef:
    def __init__(self, store, key):
        self._store = store
        self._key = key

    def get(self):
        return FakeFirestoreDocSnap(self._store.get(self._key))

    def set(self, data):
        self._store[self._key] = data


class FakeFirestoreCollection:
    def __init__(self, store):
        self._store = store

    def document(self, doc_id):
        return FakeFirestoreDocRef(self._store, doc_id)


class FakeFirestoreClient:
    def __init__(self):
        self.collections = {}

    def collection(self, name):
        col = self.collections.setdefault(name, {})
        return FakeFirestoreCollection(col)


class GetArrivalsTests(unittest.TestCase):
    def setUp(self):
        main._CACHE.clear()

    def test_missing_stop_id_returns_bad_request(self):
        with patch.object(main.https_fn, "Response", FakeResponse):
            response = main.get_arrivals(FakeRequest({}))

        self.assertEqual(response.status, 400)
        self.assertIn("stopId required", response.body)

    def test_invalid_or_traversal_stop_id_rejected_before_upstream_or_cache(self):
        malicious_inputs = [
            "../agencies-with-coverage",
            "40_990003/../../trips-for-route/40_100479",
            "40_990003?foo=bar",
            "40_990003#frag",
            "not-a-valid-stop",
            "40_" + ("A" * 40),
            "1_75403",  # Non-Link bus stop rejected by 72-stop Link allowlist
            "40_999999",  # Synthetic non-existent stop rejected before hitting OBA
        ]
        for bad_stop in malicious_inputs:
            with patch.dict(main.os.environ, {"OBA_API_KEY": "test-key"}, clear=True), \
                patch.object(main.https_fn, "Response", FakeResponse), \
                patch.object(main.requests, "get") as mock_get:
                response = main.get_arrivals(FakeRequest({"stopId": bad_stop}))
                self.assertEqual(response.status, 400, msg=f"Expected 400 for {bad_stop!r}")
                self.assertIn("Invalid stopId", response.body)
                mock_get.assert_not_called()

        self.assertEqual(len(arrivals_proxy.allowed_link_stop_ids()), 72)
        for valid_stop in ("40_990003", "40_N23-T1", "40_E31-T2", "40_S07-T1"):
            self.assertTrue(arrivals_proxy.is_valid_stop_id(valid_stop), msg=valid_stop)

    def test_redact_secrets_strips_oba_api_key_from_exception_urls(self):
        raw_err = (
            "503 Server Error for url: "
            "https://api.pugetsound.onebusaway.org/api/where/trips-for-route/40_100479.json"
            "?key=LIVE_SECRET_KEY_999&includeStatus=true"
        )
        redacted = arrivals_proxy.redact_secrets(raw_err, "LIVE_SECRET_KEY_999")
        self.assertNotIn("LIVE_SECRET_KEY_999", redacted)
        self.assertIn("key=[REDACTED]", redacted)

    def test_missing_api_key_returns_app_safe_error(self):
        with patch.dict(main.os.environ, {}, clear=True), patch.object(main.https_fn, "Response", FakeResponse):
            response = main.get_arrivals(FakeRequest({"stopId": "40_990003"}))

        self.assertEqual(response.status, 503)
        self.assertNotIn("API key", response.body)

    def test_success_snaps_window_params_into_canonical_buckets_and_shares_cache(self):
        upstream_response = Mock()
        upstream_response.text = '{"currentTime": 1795389500000, "data": {"entry": {"arrivalsAndDepartures": []}}}'
        upstream_response.raise_for_status.return_value = None

        with patch.dict(main.os.environ, {"OBA_API_KEY": "test-key"}, clear=True), \
            patch.object(main.https_fn, "Response", FakeResponse), \
            patch.object(main.requests, "get", return_value=upstream_response) as mock_get:
            # 75m and 110m (> 60m) + arbitrary minutesBefore values both snap to `(2, 120)` and share L1!
            first_response = main.get_arrivals(
                FakeRequest({"stopId": "40_990003", "minutesBefore": "0", "minutesAfter": "75"})
            )
            second_response = main.get_arrivals(
                FakeRequest({"stopId": "40_990003", "minutesBefore": "17", "minutesAfter": "110"})
            )
            # Standard <= 60m requests (e.g. 45m, default 60m) all snap to `(2, 60)` and share L1!
            short_first = main.get_arrivals(
                FakeRequest({"stopId": "40_990003", "minutesBefore": "1", "minutesAfter": "45"})
            )
            short_second = main.get_arrivals(FakeRequest({"stopId": "40_990003"}))

        self.assertEqual(first_response.status, 200)
        self.assertEqual(first_response.headers.get("X-Soundly-Source"), "UPSTREAM_LIVE")
        self.assertEqual(second_response.status, 200)
        self.assertEqual(second_response.headers.get("X-Soundly-Source"), "L1_FRESH")
        self.assertEqual(short_first.headers.get("X-Soundly-Source"), "UPSTREAM_LIVE")
        self.assertEqual(short_second.headers.get("X-Soundly-Source"), "L1_FRESH")
        self.assertEqual(mock_get.call_count, 2)
        self.assertEqual(mock_get.call_args_list[0].kwargs["params"]["minutesBefore"], 2)
        self.assertEqual(mock_get.call_args_list[0].kwargs["params"]["minutesAfter"], 120)
        self.assertEqual(mock_get.call_args_list[1].kwargs["params"]["minutesBefore"], 2)
        self.assertEqual(mock_get.call_args_list[1].kwargs["params"]["minutesAfter"], 60)

    def test_l2_firestore_writes_throttled_while_l1_refreshes_every_6s(self):
        fs = FakeFirestoreClient()
        set_calls = 0
        orig_collection = fs.collection

        class CountingDocRef(FakeFirestoreDocRef):
            def set(self, data):
                nonlocal set_calls
                set_calls += 1
                super().set(data)

        class CountingCollection(FakeFirestoreCollection):
            def document(self, doc_id):
                return CountingDocRef(self._store, doc_id)

        fs.collection = lambda name: CountingCollection(fs.collections.setdefault(name, {}))
        l1 = {}

        def make_resp(ts_ms):
            r = Mock(text=f'{{"currentTime": {ts_ms}, "data": {{"entry": {{"arrivalsAndDepartures": []}}}}}}')
            r.raise_for_status.return_value = None
            return r

        req_mod = types.SimpleNamespace(
            get=Mock(
                side_effect=[
                    make_resp(1_000_000),
                    make_resp(1_007_000),
                    make_resp(1_015_000),
                    make_resp(1_032_000),
                ]
            ),
            RequestException=Exception,
        )

        # t=0s (writes L2 #1), t=7s (L1 refresh only), t=15s (L1 refresh only), t=32s (>=30s -> writes L2 #2)
        for t_sec in (100.0, 107.0, 115.0, 132.0):
            _, status, headers = arrivals_proxy.resolve_arrivals(
                stop_id="40_990003",
                minutes_before=2,
                minutes_after=60,
                min_observed_at_ms=0,
                api_key="k",
                l1_cache=l1,
                requests_module=req_mod,
                fs_client=fs,
                now_fn=lambda t=t_sec: t,
            )
            self.assertEqual(status, 200)
            self.assertEqual(headers["X-Soundly-Source"], "UPSTREAM_LIVE")

        self.assertEqual(req_mod.get.call_count, 4)
        self.assertEqual(set_calls, 2)
        fs.collection = orig_collection

    def test_single_flight_coalesces_concurrent_requests_to_one_upstream_call(self):
        call_counter = 0
        counter_lock = threading.Lock()

        def slow_upstream_get(*args, **kwargs):
            nonlocal call_counter
            with counter_lock:
                call_counter += 1
            time.sleep(0.05)
            resp = Mock()
            resp.text = '{"currentTime": 1795389505000, "data": {"entry": {"arrivalsAndDepartures": []}}}'
            resp.raise_for_status.return_value = None
            return resp

        fake_req = types.SimpleNamespace(get=slow_upstream_get, RequestException=Exception)
        l1 = {}

        with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
            futures = [
                pool.submit(
                    arrivals_proxy.resolve_arrivals,
                    stop_id="40_990003",
                    minutes_before=0,
                    minutes_after=60,
                    min_observed_at_ms=0,
                    api_key="test-key",
                    l1_cache=l1,
                    requests_module=fake_req,
                )
                for _ in range(16)
            ]
            results = [f.result() for f in futures]

        self.assertEqual(call_counter, 1)
        self.assertTrue(all(status == 200 for _, status, _ in results))

    def test_monotonic_guard_prevents_older_payload_overwriting_newer_state(self):
        fs = FakeFirestoreClient()
        l1 = {}
        newer_body = '{"currentTime": 2000000, "data": {"entry": {"arrivalsAndDepartures": [{"tripId": "new"}]}}}'
        older_body = '{"currentTime": 1000000, "data": {"entry": {"arrivalsAndDepartures": [{"tripId": "old"}]}}}'

        resp_new = Mock(text=newer_body)
        resp_new.raise_for_status.return_value = None
        resp_old = Mock(text=older_body)
        resp_old.raise_for_status.return_value = None

        req_mod = types.SimpleNamespace(get=Mock(side_effect=[resp_new, resp_old]), RequestException=Exception)

        # First call at t=100 stores currentTime=2000000
        arrivals_proxy.resolve_arrivals(
            stop_id="40_990003",
            minutes_before=0,
            minutes_after=60,
            min_observed_at_ms=0,
            api_key="k",
            l1_cache=l1,
            requests_module=req_mod,
            fs_client=fs,
            now_fn=lambda: 100.0,
        )
        # Second call at t=120 (after fresh TTL expired) receives out-of-order older currentTime=1000000
        body, status, _ = arrivals_proxy.resolve_arrivals(
            stop_id="40_990003",
            minutes_before=0,
            minutes_after=60,
            min_observed_at_ms=0,
            api_key="k",
            l1_cache=l1,
            requests_module=req_mod,
            fs_client=fs,
            now_fn=lambda: 120.0,
        )

        self.assertEqual(status, 200)
        self.assertIn('"new"', body)

    def test_ap_stale_fallback_serves_200_during_oba_outage(self):
        fs = FakeFirestoreClient()
        l1 = {}
        good_body = '{"currentTime": 1795389500000, "data": {"entry": {"arrivalsAndDepartures": [{"tripId": "t1"}]}}}'
        good_resp = Mock(text=good_body)
        good_resp.raise_for_status.return_value = None

        # Populate L1/L2 at t=1000.0
        arrivals_proxy.resolve_arrivals(
            stop_id="40_990003",
            minutes_before=0,
            minutes_after=60,
            min_observed_at_ms=0,
            api_key="k",
            l1_cache=l1,
            requests_module=types.SimpleNamespace(get=Mock(return_value=good_resp), RequestException=Exception),
            fs_client=fs,
            now_fn=lambda: 1000.0,
        )

        # Clear L1 (simulate cold Cloud Run instance) & simulate OBA 503 outage 45s later (t=1045.0).
        l1.clear()
        failing_req = types.SimpleNamespace(
            get=Mock(side_effect=Exception("OBA timeout")),
            RequestException=Exception,
        )
        body, status, headers = arrivals_proxy.resolve_arrivals(
            stop_id="40_990003",
            minutes_before=0,
            minutes_after=60,
            min_observed_at_ms=0,
            api_key="k",
            l1_cache=l1,
            requests_module=failing_req,
            fs_client=fs,
            now_fn=lambda: 1045.0,
        )

        self.assertEqual(status, 200)
        self.assertEqual(headers["X-Soundly-Source"], "L2_STALE_FALLBACK")
        self.assertIn('"t1"', body)

    def test_ap_l3_static_gtfs_fallback_when_oba_dark_beyond_180s(self):
        fs = FakeFirestoreClient()
        now_sec = 2000.0
        now_ms = int(now_sec * 1000)

        # Seed static schedule fallback in Firestore for stop `40_990003`.
        fs.collection("schedule_fallback").document("40_990003").set(
            {
                "stop_id": "40_990003",
                "generated_at_ms": now_ms - 60_000,
                "departures": [
                    {
                        "tripId": "40_trip_in_window",
                        "routeShortName": "1 Line",
                        "tripHeadsign": "Lynnwood City Center",
                        "scheduledArrivalTime": now_ms + 10 * 60 * 1000,
                    },
                    {
                        "tripId": "40_trip_too_late",
                        "routeShortName": "1 Line",
                        "tripHeadsign": "Lynnwood City Center",
                        "scheduledArrivalTime": now_ms + 180 * 60 * 1000,
                    },
                ],
            }
        )

        failing_req = types.SimpleNamespace(
            get=Mock(side_effect=Exception("OBA completely down")),
            RequestException=Exception,
        )
        body, status, headers = arrivals_proxy.resolve_arrivals(
            stop_id="40_990003",
            minutes_before=0,
            minutes_after=60,
            min_observed_at_ms=0,
            api_key="k",
            l1_cache={},
            requests_module=failing_req,
            fs_client=fs,
            now_fn=lambda: now_sec,
        )

        self.assertEqual(status, 200)
        self.assertEqual(headers["X-Soundly-Source"], "L3_STATIC_GTFS")
        decoded = json.loads(body)
        arrivals = decoded["data"]["entry"]["arrivalsAndDepartures"]
        self.assertEqual(len(arrivals), 1)
        self.assertEqual(arrivals[0]["tripId"], "40_trip_in_window")
        self.assertEqual(arrivals[0]["predictedArrivalTime"], 0)
        self.assertEqual(arrivals[0]["status"], "scheduled")

    def test_ap_l3_stale_schedule_fallback_rejected_beyond_36h(self):
        fs = FakeFirestoreClient()
        now_sec = 200_000.0
        now_ms = int(now_sec * 1000)

        # Document older than 36h must return 502 instead of a misleading 200 empty schedule.
        fs.collection("schedule_fallback").document("40_990003").set(
            {
                "stop_id": "40_990003",
                "generated_at_ms": now_ms - (37 * 3600 * 1000),
                "departures": [],
            }
        )
        failing_req = types.SimpleNamespace(
            get=Mock(side_effect=Exception("OBA completely down")),
            RequestException=Exception,
        )
        _, status, headers = arrivals_proxy.resolve_arrivals(
            stop_id="40_990003",
            minutes_before=2,
            minutes_after=60,
            min_observed_at_ms=0,
            api_key="k",
            l1_cache={},
            requests_module=failing_req,
            fs_client=fs,
            now_fn=lambda: now_sec,
        )
        self.assertEqual(status, 502)
        self.assertEqual(headers["X-Soundly-Source"], "UPSTREAM_UNAVAILABLE")


if __name__ == "__main__":
    unittest.main()
