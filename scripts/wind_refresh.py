#!/usr/bin/env python3
"""Fetch a 06:00 BRT-to-06:00 BRT window of NOAA GFS 10 m wind."""

import argparse
import json
import subprocess
import tempfile
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

NOAA = "https://noaa-gfs-bdp-pds.s3.amazonaws.com"
EXPERIMENT = "marola-wind"
# NOAA's public 1° product covers every longitude and latitude.
GRID = {
    "type": "structured",
    "nx": 360,
    "ny": 181,
    "lon0": 0,
    "lat0": -90,
    "dx": 1,
    "dy": 1,
}


def request(url, method="GET", data=None):
    headers = {"Content-Type": "application/json"}
    if method == "PUT":
        headers["Content-Type"] = "application/octet-stream"
    with urlopen(Request(url, data=data, method=method, headers=headers), timeout=45) as response:
        content = response.read()
    return json.loads(content) if content else {}


def download(cycle, lead, destination):
    filename = f"gfs.t00z.pgrb2.0p25.f{lead:03d}"
    url = f"{NOAA}/gfs.{cycle:%Y%m%d}/00/atmos/{filename}"
    with urlopen(url + ".idx", timeout=45) as response:
        records = response.read().decode().splitlines()
    (start,) = [i for i, row in enumerate(records) if ":UGRD:10 m above ground:" in row]
    if ":VGRD:10 m above ground:" not in records[start + 1]:
        raise ValueError("Expected adjacent GFS 10 m wind records")
    first, stop = (int(records[i].split(":")[1]) for i in (start, start + 2))
    request = Request(url, headers={"Range": f"bytes={first}-{stop - 1}"})
    with urlopen(request, timeout=180) as response:
        data = response.read()
        if response.status != 206 or len(data) != stop - first:
            raise ValueError("Incomplete GFS wind range")
        destination.write_bytes(data)


def decode(destination, cycle, lead):
    metadata = subprocess.check_output(
        [
            "grib_get",
            "-p",
            "shortName,level,dataDate,dataTime,endStep,uvRelativeToGrid",
            destination,
        ],
        text=True,
    ).splitlines()
    expected = f"10 {cycle:%Y%m%d} 0 {lead} 0"
    if sorted(metadata) != [f"10u {expected}", f"10v {expected}"]:
        raise ValueError(f"unexpected GFS wind messages for f{lead:03d}")

    components = {}
    for field, key in (("10u", "u10_cms"), ("10v", "v10_cms")):
        rows = subprocess.check_output(
            ["grib_get_data", "-w", f"shortName={field}", destination], text=True
        ).splitlines()[1:]
        # Hourly leads are available on the quarter-degree product.
        # Sample every fourth point on both axes for the public 1-degree grid.
        if len(rows) != 1440 * 721:
            raise ValueError(f"incomplete {field} grid for f{lead:03d}")
        values = [0] * (GRID["nx"] * GRID["ny"])
        for index, row in enumerate(rows[::4]):
            if (index // GRID["nx"]) % 4:
                continue
            lat, lon, value = map(float, row.split())
            y, x = divmod(index, GRID["nx"])
            y = GRID["ny"] - 1 - y // 4
            if lat != GRID["lat0"] + y * GRID["dy"] or lon != GRID["lon0"] + x * GRID["dx"]:
                raise ValueError(f"unexpected {field} grid coordinates for f{lead:03d}")
            values[y * GRID["nx"] + x] = round(value * 100)
        components[key] = values
    return components


def iso(timestamp):
    return timestamp.isoformat().replace("+00:00", "Z")


def forecast(cycle):
    steps = []
    with tempfile.TemporaryDirectory() as directory:
        grib = Path(directory) / "wind.grib2"
        for lead in range(9, 33):
            if steps:
                time.sleep(1)
            download(cycle, lead, grib)
            valid = cycle + timedelta(hours=lead)
            steps.append({"lead_h": lead, "valid_time": iso(valid), **decode(grib, cycle, lead)})
    return {"schema": 1, "run_init": iso(cycle), "grid": GRID, "steps": steps}


def publish(tracking, output, document):
    api = tracking.rstrip("/") + "/api/2.0/"

    def post(path, data):
        return request(api + "mlflow/" + path, "POST", json.dumps(data).encode())

    try:
        result = request(api + f"mlflow/experiments/get-by-name?experiment_name={EXPERIMENT}")
        experiment = result["experiment"]["experiment_id"]
    except HTTPError as error:
        if error.code != 404:
            raise
        experiment = post("experiments/create", {"name": EXPERIMENT})["experiment_id"]

    cycle = datetime.fromisoformat(document["run_init"]).astimezone(UTC)
    slot = f"cycle{cycle.hour // 6 + 1}"
    span = f"{document['steps'][-1]['lead_h']}h"

    cycle_key = f"{iso(cycle)}/global-1deg"
    existing = post(
        "runs/search",
        {
            "experiment_ids": [experiment],
            "filter": f"tags.`forecast.cycle_key` = '{cycle_key}'",
            "max_results": 2,
        },
    ).get("runs", [])
    if len(existing) > 1:
        raise ValueError(f"Multiple MLflow runs for wind cycle {cycle_key}")
    if existing:
        run = existing[0]["info"]
    else:
        run = post(
            "runs/create",
            {
                "experiment_id": experiment,
                "run_name": f"{cycle:%Y-%m-%d}-{slot}-1deg-{span}",
                "start_time": time.time_ns() // 1_000_000,
                "tags": [
                    {"key": "forecast.cycle_key", "value": cycle_key},
                    {"key": "forecast.source", "value": "NOAA GFS 1°"},
                    {"key": "forecast.product", "value": "marola-wind"},
                    {"key": "forecast.domain", "value": "global"},
                    {"key": "forecast.kind", "value": "operational-forecast"},
                    {"key": "forecast.grid", "value": "1deg"},
                    {"key": "forecast.cycle", "value": slot},
                    {"key": "forecast.span", "value": span},
                    {"key": "forecast.run_init", "value": document["run_init"]},
                    {"key": "forecast.valid_from", "value": document["steps"][0]["valid_time"]},
                ],
            },
        )["run"]["info"]
    run_id = run["run_id"]

    def finish(status):
        post(
            "runs/update",
            {"run_id": run_id, "status": status, "end_time": time.time_ns() // 1_000_000},
        )

    payload = json.dumps(document, separators=(",", ":")).encode()
    uri = run["artifact_uri"]
    if not uri.startswith("mlflow-artifacts:/"):
        raise ValueError("marola-wind requires proxied MLflow artifacts")
    artifact = quote(uri.removeprefix("mlflow-artifacts:/").strip("/"))
    artifact_url = api + f"mlflow-artifacts/artifacts/{artifact}/latest.json"
    if run["status"] == "FINISHED":
        if request(artifact_url) != document:
            raise ValueError(f"Completed wind cycle {cycle_key} has different forecast data")
    else:
        try:
            request(artifact_url, "PUT", payload)
        except (OSError, ValueError):
            finish("FAILED")
            raise
        finish("FINISHED")

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=output.parent, delete=False) as temporary:
        staged = Path(temporary.name)
        try:
            temporary.write(payload)
            temporary.close()
            staged.chmod(0o644)
            staged.replace(output)
        finally:
            staged.unlink(missing_ok=True)
    print(f"Published {document['run_init']} wind forecast from MLflow run {run_id}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tracking-uri", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    local_date = (datetime.now(ZoneInfo("America/Sao_Paulo")) - timedelta(hours=6)).date()
    cycle = datetime(local_date.year, local_date.month, local_date.day, tzinfo=UTC)
    publish(args.tracking_uri, args.output, forecast(cycle))


if __name__ == "__main__":
    main()
