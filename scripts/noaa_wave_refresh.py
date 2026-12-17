#!/usr/bin/env python3
"""Publish seven days of NOAA GFS-Wave fields on the Marola regional grid."""

import argparse
import fcntl
import json
import math
import shutil
import subprocess
import tempfile
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.request import Request, urlopen

NOAA = "https://noaa-gfs-bdp-pds.s3.amazonaws.com"
MODEL = "gfs-wave"
ARM = "gsouth.0p25"
GRID = {"type": "structured", "nx": 81, "ny": 81, "lon0": -52, "lat0": -32, "dx": 0.1, "dy": 0.1}
GRID_LABEL = "0.25° → 0.1°"
CYCLE_FORMAT = "%Y-%m-%dT%HZ"
LEADS = range(0, 169, 3)
FIELDS = (
    ("UGRD", "u10_cms", 100),
    ("VGRD", "v10_cms", 100),
    ("HTSGW", "hs_cm", 100),
    ("PERPW", "tp_s", 1),
    ("DIRPW", "dir_deg", 1),
)


def available_cycle(now):
    ready = now - timedelta(hours=5)
    return ready.replace(hour=ready.hour // 6 * 6, minute=0, second=0, microsecond=0)


def read(url, headers=None):
    with urlopen(Request(url, headers=headers or {}), timeout=45) as response:
        return response.headers, response.read()


def download(cycle, lead, destination):
    url = (
        f"{NOAA}/gfs.{cycle:%Y%m%d}/{cycle:%H}/wave/gridded/"
        f"gfswave.t{cycle:%H}z.{ARM}.f{lead:03d}.grib2"
    )
    _, inventory = read(url + ".idx")
    rows = [line.split(":") for line in inventory.decode("ascii").splitlines()]
    first = next((i for i, row in enumerate(rows) if row[3] == FIELDS[0][0]), len(rows))
    selected = rows[first : first + len(FIELDS)]
    timing = "anl" if lead == 0 else f"{lead} hour fcst"
    expected = [[f"d={cycle:%Y%m%d%H}", name, "surface", timing] for name, _, _ in FIELDS]
    if [row[2:6] for row in selected] != expected or first + len(FIELDS) >= len(rows):
        raise ValueError(f"unexpected GRIB inventory for {url}")
    start = int(selected[0][1])
    end = int(rows[first + len(FIELDS)][1]) - 1
    headers, payload = read(url, {"Range": f"bytes={start}-{end}"})
    if not headers.get("Content-Range", "").startswith(f"bytes {start}-{end}/") or (
        len(payload) != end - start + 1
    ):
        raise ValueError(f"incomplete GRIB data for {url}")
    destination.write_bytes(payload)


def nearby_cells():
    # Work in integer twentieths of a degree. NOAA cells are five units apart.
    for y in range(GRID["ny"]):
        lat = GRID["lat0"] * 20 + y * 2
        for x in range(GRID["nx"]):
            lon = (GRID["lon0"] + 360) * 20 + x * 2
            longitude_scale = math.cos(math.radians(lat / 20)) ** 2
            cells = [
                (j, i)
                for j in range((lat - 10 + 4) // 5 * 5, lat + 11, 5)
                for i in range((lon - 10 + 4) // 5 * 5, lon + 11, 5)
            ]
            yield sorted(
                cells,
                key=lambda point: (point[0] - lat) ** 2 + (point[1] - lon) ** 2 * longitude_scale,
            )


def frame(cycle, lead, grib, neighbors):
    download(cycle, lead, grib)
    metadata = subprocess.check_output(
        ["grib_get", "-p", "dataDate,dataTime,endStep,Ni,Nj", grib], text=True
    ).splitlines()
    if metadata != [f"{cycle:%Y%m%d} {int(cycle.strftime('%H%M'))} {lead} 1440 277"] * len(FIELDS):
        raise ValueError(f"unexpected NOAA grid or timestamps for f{lead:03d}")

    # ecCodes prints a fresh header for each message and omits bitmap-masked cells.
    south = GRID["lat0"] * 20 - 10
    west = (GRID["lon0"] + 360) * 20 - 10
    north = south + (GRID["ny"] - 1) * 2 + 20
    east = west + (GRID["nx"] - 1) * 2 + 20
    fields = []
    with tempfile.TemporaryFile(mode="w+t") as decoded:
        subprocess.run(["grib_get_data", grib], stdout=decoded, check=True)
        decoded.seek(0)
        for row in decoded:
            if row.startswith("Latitude"):
                fields.append({})
                continue
            lat, lon, value = row.split()
            latitude = round(float(lat) * 20)
            longitude = round(float(lon) * 20)
            if south <= latitude <= north and west <= longitude <= east:
                fields[-1][latitude, longitude] = float(value)
    if len(fields) != len(FIELDS) or any(not field for field in fields):
        raise ValueError(f"missing regional NOAA fields for f{lead:03d}")

    # All five values come from the same wet cell.
    wet = set.intersection(*(set(field) for field in fields))
    if len(wet) < GRID["nx"] * GRID["ny"] // 20:
        raise ValueError(f"insufficient ocean coverage for f{lead:03d}")
    points = [next((cell for cell in cells if cell in wet), None) for cells in neighbors]
    values = {
        key: [round(field[point] * scale) if point is not None else None for point in points]
        for (_, key, scale), field in zip(FIELDS, fields, strict=True)
    }
    values["dir_deg"] = [angle % 360 if angle is not None else None for angle in values["dir_deg"]]
    return values


def write_json(path, document):
    path.write_text(json.dumps(document, separators=(",", ":"), allow_nan=False) + "\n")


def publish(output, cycle):
    run = cycle.strftime(CYCLE_FORMAT)
    latest = output / "latest.json"
    if latest.exists() and json.loads(latest.read_text())["run_init"] >= run:
        return

    path = Path(run) / MODEL / ARM
    model_ref = {"model": MODEL, "arm": ARM, "grid_label": GRID_LABEL}
    with tempfile.TemporaryDirectory(dir=output, prefix=".stage-") as temporary:
        stage = Path(temporary)
        run_dir = stage / path
        previous = output / run
        if not previous.exists():
            run_dir.mkdir(parents=True)
            steps = []
            neighbors = list(nearby_cells())
            for lead in LEADS:
                valid = (cycle + timedelta(hours=lead)).strftime("%Y-%m-%dT%H:%M:%SZ")
                name = f"step-{lead:03d}.json"
                write_json(
                    run_dir / name,
                    {
                        "schema": 1,
                        "grid": GRID,
                        "valid_time": valid,
                        "lead_h": lead,
                        **frame(cycle, lead, stage / "wave.grib2", neighbors),
                    },
                )
                steps.append({"valid_time": valid, "lead_h": lead, "file": name})

            write_json(
                run_dir / "index.json",
                {
                    "schema": 1,
                    **model_ref,
                    "run_init": run,
                    "cycle": f"{cycle:%H}Z",
                    "grid": GRID,
                    "steps": steps,
                    "forcing": {
                        "source": "NOAA GFS",
                        "cycle": run,
                        "dataset": f"gfs.t{cycle:%H}z.pgrb2.0p25",
                        "wind_level": "10 m",
                    },
                    "source": NOAA,
                    "licence": "U.S. Government public data",
                    "note": "Nearest wet NOAA cell. PERPW is the NOAA primary wave mean period.",
                },
            )
            (stage / run).rename(previous)

        pointer = stage / "latest.json"
        write_json(
            pointer,
            {
                "schema": 1,
                "run_init": run,
                "generated": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "models": [{**model_ref, "index": (path / "index.json").as_posix()}],
            },
        )
        pointer.replace(latest)

    # Let visitors finish loading their earlier cycle and keep disk use bounded.
    cutoff = (cycle - timedelta(days=2)).strftime(CYCLE_FORMAT)
    for directory in output.glob("????-??-??T??Z"):
        if directory.is_dir() and directory.name < cutoff:
            shutil.rmtree(directory)
    print(f"Published NOAA GFS-Wave {run} with {len(LEADS)} steps through +168 h", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    with (args.output / ".refresh.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for stage in args.output.glob(".stage-*"):
            shutil.rmtree(stage)
        publish(args.output, available_cycle(datetime.now(UTC)))


if __name__ == "__main__":
    main()
