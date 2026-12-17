import json
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path
from unittest.mock import patch

import noaa_wave_refresh as wave


class NoaaWaveRefreshTests(unittest.TestCase):
    def test_cycle_selection_uses_utc_and_waits_for_noaa(self):
        self.assertEqual(
            wave.available_cycle(datetime(2026, 12, 17, 4, 59, tzinfo=UTC)),
            datetime(2026, 12, 16, 18, tzinfo=UTC),
        )
        self.assertEqual(
            wave.available_cycle(datetime(2026, 12, 17, 5, tzinfo=UTC)),
            datetime(2026, 12, 17, 0, tzinfo=UTC),
        )

    def test_failed_cycle_keeps_the_old_pointer_and_publishes_no_partial_run(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            old = output / "latest.json"
            old.write_text('{"run_init":"2026-12-16T12Z"}')
            cycle = datetime(2026, 12, 16, 18, tzinfo=UTC)
            with patch.object(wave, "frame", side_effect=ValueError("bad GRIB")):
                with self.assertRaisesRegex(ValueError, "bad GRIB"):
                    wave.publish(output, cycle)
            self.assertEqual(json.loads(old.read_text())["run_init"], "2026-12-16T12Z")
            self.assertEqual(list(output.iterdir()), [old])

    def test_full_cycle_is_published_once_with_all_57_steps(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            cycle = datetime(2026, 12, 16, 18, tzinfo=UTC)
            with patch.object(wave, "frame", return_value={}) as frame:
                wave.publish(output, cycle)
                wave.publish(output, cycle)
                self.assertEqual(frame.call_count, 57)
            latest = json.loads((output / "latest.json").read_text())
            index = output / latest["models"][0]["index"]
            steps = json.loads(index.read_text())["steps"]
            self.assertEqual([step["lead_h"] for step in steps], list(range(0, 169, 3)))
            self.assertEqual(steps[-1]["valid_time"], "2026-12-23T18:00:00Z")
            self.assertTrue(all((index.parent / step["file"]).is_file() for step in steps))
