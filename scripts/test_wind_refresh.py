import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from wind_refresh import GRID, publish


class PublishTest(unittest.TestCase):
    def test_global_grid_covers_every_longitude_and_latitude(self):
        self.assertEqual(
            (GRID["nx"], GRID["ny"], GRID["lon0"], GRID["lat0"], GRID["dx"], GRID["dy"]),
            (360, 181, 0, -90, 1, 1),
        )

    def test_replay_reuses_finished_run_and_failed_upload_preserves_feed(self):
        forecast = {
            "run_init": "2026-12-04T00:00:00Z",
            "steps": [{"lead_h": 9, "valid_time": "2026-12-04T09:00:00Z"}],
        }
        calls = []
        runs = {}

        def mlflow(url, method="GET", data=None):
            calls.append((url, method, data))
            if "get-by-name" in url:
                return {"experiment": {"experiment_id": "1"}}
            if url.endswith("runs/search"):
                return {
                    "runs": [
                        {"info": info}
                        for key, info in runs.items()
                        if key in json.loads(data)["filter"]
                    ]
                }
            if url.endswith("runs/update"):
                update = json.loads(data)
                runs[update["run_id"]]["status"] = update["status"]
            if method == "GET" and url.endswith("/latest.json"):
                return json.loads(
                    next(body for target, verb, body in calls if target == url and verb == "PUT")
                )
            if url.endswith("runs/create"):
                key = next(
                    tag["value"]
                    for tag in json.loads(data)["tags"]
                    if tag["key"] == "forecast.cycle_key"
                )
                info = {
                    "run_id": key,
                    "status": "RUNNING",
                    "artifact_uri": f"mlflow-artifacts:/1/{len(calls)}/artifacts",
                }
                runs[key] = info
                return {"run": {"info": info}}
            return {}

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("wind_refresh.request", side_effect=mlflow),
        ):
            output = Path(directory) / "latest.json"
            publish("http://tracking", output, forecast)
            publish("http://tracking", output, forecast)
            uploads = [(url, data) for url, method, data in calls if method == "PUT"]
            create = json.loads(
                next(data for url, method, data in calls if url.endswith("runs/create"))
            )
            tags = {tag["key"]: tag["value"] for tag in create["tags"]}
            self.assertEqual(tags["forecast.source"], "NOAA GFS 1°")
            self.assertEqual(tags["forecast.grid"], "1deg")
            self.assertEqual(len(uploads), 1)
            self.assertEqual(sum(url.endswith("runs/create") for url, _, _ in calls), 1)
            self.assertEqual(uploads[0][1], output.read_bytes())
            self.assertEqual(create["run_name"], "2026-12-04-cycle1-1deg-9h")

            def unavailable(url, method="GET", data=None):
                if method == "PUT":
                    raise OSError("artifact store unavailable")
                return mlflow(url, method, data)

            with patch("wind_refresh.request", side_effect=unavailable), self.assertRaises(OSError):
                publish("http://tracking", output, {**forecast, "run_init": "2026-12-05T00:00:00Z"})
            self.assertEqual(output.read_bytes(), uploads[0][1])


if __name__ == "__main__":
    unittest.main()
