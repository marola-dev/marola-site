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
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

NOAA = "https://nomads.ncep.noaa.gov/cgi-bin/filter_gfs_0p25.pl"
EXPERIMENT = "marola-wind"
# 0.25° grid covering the Brazilian coast and the adjacent Atlantic.
GRID = {
    "type": "structured",
    "nx": 133,
    "ny": 165,
    "lon0": -62,
    "lat0": -36,
    "dx": 0.25,
    "dy": 0.25,
}


def request(url, method="GET", data=None):
    headers = {"Content-Type": "application/json"}
    if method == "PUT":
        headers["Content-Type"] = "application/octet-stream"
    with urlopen(Request(url, data=data, method=method, headers=headers), timeout=45) as response:
        content = response.read()
    return json.loads(content) if content else {}


def download(cycle, lead, destination):
    params = urlencode(
        {
            "file": f"gfs.t00z.pgrb2.0p25.f{lead:03d}",
            "lev_10_m_above_ground": "on",
            "var_UGRD": "on",
            "var_VGRD": "on",
            "subregion": "",
            "leftlon": GRID["lon0"] + 360,
            "rightlon": GRID["lon0"] + 360 + (GRID["nx"] - 1) * GRID["dx"],
            "bottomlat": GRID["lat0"],
            "toplat": GRID["lat0"] + (GRID["ny"] - 1) * GRID["dy"],
            "dir": f"/gfs.{cycle:%Y%m%d}/00/atmos",
        }
    )
    with urlopen(f"{NOAA}?{params}", timeout=45) as response:
        destination.write_bytes(response.read())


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
        if len(rows) != GRID["nx"] * GRID["ny"]:
            raise ValueError(f"incomplete {field} grid for f{lead:03d}")
        values = []
        for index, row in enumerate(rows):
            lat, lon, value = map(float, row.split())
            y, x = divmod(index, GRID["nx"])
            if lat != GRID["lat0"] + y * GRID["dy"] or lon != GRID["lon0"] + 360 + x * GRID["dx"]:
                raise ValueError(f"unexpected {field} grid coordinates for f{lead:03d}")
            values.append(round(value * 100))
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

    run = post(
        "runs/create",
        {
            "experiment_id": experiment,
            "run_name": f"NOAA GFS 10 m wind {document['run_init']}",
            "start_time": time.time_ns() // 1_000_000,
            "tags": [
                {"key": "forecast.source", "value": "NOAA GFS 0.25°"},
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
    try:
        uri = run["artifact_uri"]
        if not uri.startswith("mlflow-artifacts:/"):
            raise ValueError("marola-wind requires proxied MLflow artifacts")
        artifact = quote(uri.removeprefix("mlflow-artifacts:/").strip("/"))
        request(api + f"mlflow-artifacts/artifacts/{artifact}/latest.json", "PUT", payload)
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
