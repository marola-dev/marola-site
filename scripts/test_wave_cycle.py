import unittest
from datetime import UTC, datetime, timedelta
from unittest.mock import patch
from urllib.error import HTTPError

from wave_cycle import newest, ready


class WaveCycleTest(unittest.TestCase):
    now = datetime(2026, 12, 27, 14, 20, tzinfo=UTC)
    old = now - timedelta(days=4)

    @patch("wave_cycle.ready")
    def test_after_outage_only_newest_ready_slot(self, check):
        check.side_effect = [False, True]
        self.assertEqual(newest(self.now, self.old), "2026-12-27T06Z")
        self.assertEqual([c.args[0].hour for c in check.call_args_list], [12, 6])

    @patch("wave_cycle.ready", return_value=True)
    def test_newest_ready_at_pickup(self, check):
        self.assertEqual(newest(self.now, self.old), "2026-12-27T12Z")
        check.assert_called_once()

    @patch("wave_cycle.ready", return_value=False)
    def test_no_replay_or_unbounded_search(self, check):
        self.assertEqual(newest(self.now, self.now.replace(hour=6, minute=0)), "")
        check.assert_called_once()
        check.reset_mock()
        self.assertEqual(newest(self.now, self.old), "")
        self.assertEqual(check.call_count, 5)

    @patch("wave_cycle.urlopen")
    def test_both_winds_required(self, fetch):
        response = fetch.return_value.__enter__.return_value
        response.read.return_value = b":UGRD:10 m above ground:168 hour fcst:"
        self.assertFalse(ready(self.now))
        response.read.return_value += b"\n:VGRD:10 m above ground:168 hour fcst:"
        self.assertTrue(ready(self.now))

    @patch("wave_cycle.urlopen")
    def test_missing_index_vs_service_failure(self, fetch):
        for code in (403, 404, 500):
            fetch.side_effect = HTTPError("url", code, "test", {}, None)
            if code == 500:
                with self.assertRaises(HTTPError):
                    ready(self.now)
            else:
                self.assertFalse(ready(self.now))
