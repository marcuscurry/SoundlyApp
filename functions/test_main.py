import unittest
import sys
import types
from unittest.mock import Mock, patch

fake_requests = types.SimpleNamespace(
    get=Mock(),
    RequestException=Exception,
)
fake_https_fn = types.SimpleNamespace(
    Response=lambda body, status=200, headers=None: FakeResponse(body, status, headers),
    Request=object,
    on_request=lambda **kwargs: (lambda function: function),
)
sys.modules.setdefault("requests", fake_requests)
fake_scheduler_fn = types.SimpleNamespace(
    on_schedule=lambda **kwargs: (lambda function: function),
    Timezone=lambda name: name,
)
fake_options = types.SimpleNamespace(
    set_global_options=lambda **kwargs: None,
    SupportedRegion=types.SimpleNamespace(US_WEST1="us-west1"),
)
sys.modules.setdefault(
    "firebase_functions",
    types.SimpleNamespace(https_fn=fake_https_fn, options=fake_options, scheduler_fn=fake_scheduler_fn),
)
sys.modules.setdefault("firebase_functions.params", types.SimpleNamespace(SecretParam=lambda name: name))

import main


class FakeRequest:
    def __init__(self, args):
        self.args = args


class FakeResponse:
    def __init__(self, body, status=200, headers=None):
        self.body = body
        self.status = status
        self.headers = headers or {}


class GetArrivalsTests(unittest.TestCase):
    def setUp(self):
        main._CACHE.clear()

    def test_missing_stop_id_returns_bad_request(self):
        with patch.object(main.https_fn, "Response", FakeResponse):
            response = main.get_arrivals(FakeRequest({}))

        self.assertEqual(response.status, 400)
        self.assertIn("stopId required", response.body)

    def test_missing_api_key_returns_app_safe_error(self):
        with patch.dict(main.os.environ, {}, clear=True), patch.object(main.https_fn, "Response", FakeResponse):
            response = main.get_arrivals(FakeRequest({"stopId": "40_990003"}))

        self.assertEqual(response.status, 503)
        self.assertNotIn("API key", response.body)

    def test_success_passes_window_params_and_caches_response(self):
        upstream_response = Mock()
        upstream_response.text = '{"data": {"entry": {"arrivalsAndDepartures": []}}}'
        upstream_response.raise_for_status.return_value = None

        with patch.dict(main.os.environ, {"OBA_API_KEY": "test-key"}, clear=True), \
            patch.object(main.https_fn, "Response", FakeResponse), \
            patch.object(main.requests, "get", return_value=upstream_response) as mock_get:
            first_response = main.get_arrivals(FakeRequest({"stopId": "40_990003", "minutesAfter": "75"}))
            second_response = main.get_arrivals(FakeRequest({"stopId": "40_990003", "minutesAfter": "75"}))

        self.assertEqual(first_response.status, 200)
        self.assertEqual(second_response.status, 200)
        self.assertEqual(mock_get.call_count, 1)
        self.assertEqual(mock_get.call_args.kwargs["params"]["minutesBefore"], 0)
        self.assertEqual(mock_get.call_args.kwargs["params"]["minutesAfter"], 75)


if __name__ == "__main__":
    unittest.main()
