#!/usr/bin/env python3
"""Run and export a global quarter-degree Marola Wave cycle with the ww3-gpu CUDA resident runtime."""

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import subprocess
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.request import Request, urlopen

import netCDF4 as nc
import numpy as np

MODEL = "ww3-gpu"
ARM = "global-0p25"
GRID_LABEL = "global · 0.25°"
GRID = {
    "type": "structured",
    "nx": 1440,
    "ny": 721,
    "lon0": -180,
    "lat0": -90,
    "dx": 0.25,
    "dy": 0.25,
}
LEADS = range(0, 49, 3)
SPINUP_HOURS = 24
GRID_CASE = Path("ww3_ufs1.1/input")
GRID_NAMELIST = "ww3_grid_glo_15mxt.nml"
GRID_PARAMETERS = "namelists_glo_15mxt.nml"
GRID_DATA = ("glo_15mxt.bot", "glo_15mxt.mask", "glo_15mxt.obs")
NOAA = "https://noaa-gfs-bdp-pds.s3.amazonaws.com"


def wind_name(init, lead):
    return f"gfs.t{init:%H}z.pgrb2.0p25.f{lead:03d}"


def download_wind(init, lead, work):
    name = wind_name(init, lead)
    url = f"{NOAA}/gfs.{init:%Y%m%d}/{init:%H}/atmos/{name}"
    with urlopen(url + ".idx", timeout=45) as response:
        rows = [line.split(":") for line in response.read().decode("ascii").splitlines()]
    wind = {}
    for row, following in zip(rows, rows[1:], strict=False):
        component = row[3]
        if row[4] != "10 m above ground" or component not in {"UGRD", "VGRD"}:
            continue
        if component in wind:
            raise ValueError(f"{name} has more than one 10 m {component} field")
        start, end = int(row[1]), int(following[1]) - 1
        request = Request(url, headers={"Range": f"bytes={start}-{end}"})
        with urlopen(request, timeout=45) as response:
            if not response.headers.get("Content-Range", "").startswith(f"bytes {start}-{end}/"):
                raise ValueError(f"{name} returned the wrong GRIB byte range")
            wind[component] = response.read()
        if len(wind[component]) != end - start + 1:
            raise ValueError(f"{name} returned a truncated {component} field")
    if wind.keys() != {"UGRD", "VGRD"}:
        raise ValueError(f"{name} does not contain both 10 m wind components")
    (work / name).write_bytes(wind["UGRD"] + wind["VGRD"])


def normalize_winds(init, work):
    # ww3_prnc requires south-to-north rows and an explicit _FillValue on each field.
    with nc.Dataset(work / "gfs_native.nc") as source:
        lat = source["latitude"][:]
        lon = source["longitude"][:]
        clock = source["time"]
        calendar = getattr(clock, "calendar", "standard")
        dates = nc.num2date(clock[:], clock.units, calendar)
        units = f"hours since {init:%Y-%m-%d %H:%M:%S}"
        if not np.array_equal(lat[::-1], np.arange(-360, 361) / 4) or not np.array_equal(
            lon, np.arange(1440) / 4
        ):
            raise ValueError("GFS winds do not have the expected global quarter-degree grid")
        if not np.array_equal(nc.date2num(dates, units, calendar), list(LEADS)):
            raise ValueError("GFS wind times do not match the requested forecast cycle")
        with nc.Dataset(work / "gfs_winds.nc", "w") as target:
            for name, dimension in source.dimensions.items():
                target.createDimension(name, len(dimension))
            for name in ("time", "latitude", "longitude", "u10", "v10"):
                variable = source[name]
                attributes = variable.__dict__.copy()
                attributes.pop("_FillValue", None)
                values = variable[:]
                if name == "latitude":
                    values = lat[::-1]
                if name in {"u10", "v10"}:
                    if (
                        variable.dimensions != ("time", "latitude", "longitude")
                        or not np.isfinite(np.ma.filled(values, np.nan)).all()
                    ):
                        raise ValueError(f"GFS {name} is incomplete or has an unexpected shape")
                    values = values[:, ::-1, :]
                fill = 1e20 if name in {"u10", "v10"} else None
                out = target.createVariable(
                    name, variable.datatype, variable.dimensions, fill_value=fill
                )
                out.setncatts(attributes)
                out[:] = values


RESIDENT_COUNTERS = (
    "W3SRCE batched launches",
    "W3XYP3 batched calls on the resident VA",
    "W3KTP3 batched calls on the resident VA",
    "W3OUTG Kokkos calls",
)


def resident_evidence(work):
    runtime = (work / "ww3_shel.out").read_text()
    parts = re.search(r"Kokkos parts[^\n]*", (work / "log.ww3").read_text())
    if not parts or not all(
        f"{part}=K" in parts[0].split() for part in ("SRCE", "XYP3", "KTP3", "OUTG")
    ):
        raise ValueError("WW3 did not select the required resident Kokkos parts")
    evidence = {}
    for label in RESIDENT_COUNTERS:
        counter = re.search(rf"^ww_kokkos: {re.escape(label)}: ([0-9]+)$", runtime, re.MULTILINE)
        if counter is None or int(counter[1]) == 0:
            raise ValueError(f"WW3 did not execute {label}")
        evidence[label] = int(counter[1])
    return evidence


def run_model(init, work, repo, binaries, grid_data):
    work.mkdir(parents=True, exist_ok=False)
    inputs = repo / "WW3/regtests" / GRID_CASE
    for name in GRID_DATA:
        shutil.copyfile(grid_data / "data_regtests" / GRID_CASE / name, work / name)
    shutil.copyfile(inputs / GRID_PARAMETERS, work / GRID_PARAMETERS)
    grid = (inputs / GRID_NAMELIST).read_text()
    (work / "ww3_grid.nml").write_text(grid.replace("../input/", ""))

    with ThreadPoolExecutor(max_workers=8) as pool:
        for _ in pool.map(lambda lead: download_wind(init, lead, work), LEADS):
            pass
    # Feed ecCodes one stream. Separate input files can leave all but the last frame masked.
    with (work / "gfs.grib2").open("wb") as combined:
        for lead in LEADS:
            with (work / wind_name(init, lead)).open("rb") as part:
                shutil.copyfileobj(part, combined)

    start = init.strftime("%Y%m%d %H%M%S")
    end = (init + timedelta(hours=LEADS[-1])).strftime("%Y%m%d %H%M%S")
    first_output = (init + timedelta(hours=SPINUP_HOURS)).strftime("%Y%m%d %H%M%S")
    (work / "ww3_prnc.nml").write_text(f"""&FORCING_NML
  FORCING%FIELD%WINDS = T
  FORCING%GRID%LATLON = T
  FORCING%TIMESTART = '{start}'
  FORCING%TIMESTOP = '{end}'
/
&FILE_NML
  FILE%FILENAME = 'gfs_winds.nc'
  FILE%LONGITUDE = 'longitude'
  FILE%LATITUDE = 'latitude'
  FILE%VAR(1) = 'u10'
  FILE%VAR(2) = 'v10'
/
""")
    (work / "ww3_shel.nml").write_text(f"""&DOMAIN_NML
  DOMAIN%START = '{start}'
  DOMAIN%STOP = '{end}'
/
&INPUT_NML
  INPUT%FORCING%WINDS = 'T'
/
&OUTPUT_TYPE_NML
  TYPE%FIELD%LIST = 'HS FP DIR WND'
/
&OUTPUT_DATE_NML
  DATE%FIELD = '{first_output}' '10800' '{end}'
/
""")
    (work / "ww3_ounf.nml").write_text(f"""&FIELD_NML
  FIELD%TIMESTART = '{first_output}'
  FIELD%TIMESTRIDE = '10800'
  FIELD%TIMECOUNT = '{len(LEADS[SPINUP_HOURS // LEADS.step :])}'
  FIELD%TIMESPLIT = 0
  FIELD%LIST = 'HS FP DIR WND'
  FIELD%SAMEFILE = T
  FIELD%TYPE = 4
/
&FILE_NML
  FILE%PREFIX = 'ww3.'
  FILE%NETCDF = 4
/
""")

    env = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith(("WW_KOKKOS_", "KOKKOS_"))
    }
    env.update(OMP_NUM_THREADS=str(min(8, len(os.sched_getaffinity(0)))), WW_KOKKOS_ALL="0")
    resident_env = {
        **env,
        "WW_KOKKOS_PRESET": "resident",
        "WW_KOKKOS_STRICT": "1",
        "WW_KOKKOS_VA_RESIDENT": "1",
        "WW_KOKKOS_VA_COUNT": "1",
        "WW_KOKKOS_VA_POISON": "1",
        "WW_KOKKOS_PROP3_COUNT": "1",
        "WW_KOKKOS_SRCE_COUNT": "1",
        "WW_KOKKOS_OUTG_COUNT": "1",
    }
    commands = {
        "ecCodes": [
            "grib_to_netcdf",
            "-D",
            "NC_FLOAT",
            "-o",
            "gfs_native.nc",
            "gfs.grib2",
        ],
        "ww3_grid": [binaries / "ww3_grid"],
        "ww3_prnc": [binaries / "ww3_prnc"],
        "ww3_shel": [binaries / "ww3_shel"],
        "ww3_ounf": [binaries / "ww3_ounf"],
    }
    for name, command in commands.items():
        print(f"Running {name}, log at {work / (name + '.out')}", flush=True)
        with (work / f"{name}.out").open("w") as log:
            subprocess.run(
                command,
                cwd=work,
                env=resident_env if name == "ww3_shel" else env,
                check=True,
                stdout=log,
                stderr=subprocess.STDOUT,
            )
        if name == "ecCodes":
            normalize_winds(init, work)
        elif name == "ww3_shel":
            resident_evidence(work)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, allow_nan=False, separators=(",", ":")) + "\n")


def export(init, work, output, repo, binaries):
    cycle = init.strftime("%Y-%m-%dT%HZ")
    relative = Path(cycle) / MODEL / ARM
    target = output / relative
    cycle_leads = [lead for lead in LEADS if lead >= SPINUP_HOURS]
    forcing = {
        "source": "NOAA GFS",
        "cycle": cycle,
        "dataset": f"gfs.t{init:%H}z.pgrb2.0p25",
        "wind_level": "10 m",
    }
    revision = subprocess.check_output(["git", "-C", repo, "rev-parse", "HEAD"], text=True).strip()
    ww3_revision = subprocess.check_output(
        ["git", "-C", repo / "WW3", "rev-parse", "HEAD"], text=True
    ).strip()
    provenance = {
        "ww3_revision": ww3_revision,
        "backend": "ww3-gpu CUDA resident",
        "resident_counters": resident_evidence(work),
        "ww3_shel_sha256": sha256(binaries / "ww3_shel"),
        "spinup_hours": SPINUP_HOURS,
        "wind_archive": NOAA,
        "wind_grib_sha256": {str(lead): sha256(work / wind_name(init, lead)) for lead in LEADS},
        "grid_source": f"WW3/regtests/{GRID_CASE}/{GRID_NAMELIST}",
        "grid_inputs_sha256": {
            name: sha256(work / name) for name in ("ww3_grid.nml", GRID_PARAMETERS, *GRID_DATA)
        },
    }

    steps = []
    with nc.Dataset(work / "ww3.field.nc") as field:
        lon = np.asarray(field["longitude"][:])
        lat = np.asarray(field["latitude"][:])
        # Recover the exact native coordinate lattice after NetCDF float32 export.
        lon_ticks, lat_ticks = np.rint(lon * 4), np.rint(lat * 4)
        if not np.allclose(lon * 4, lon_ticks, atol=1e-3, rtol=0) or not np.allclose(
            lat * 4, lat_ticks, atol=1e-3, rtol=0
        ):
            raise ValueError("WW3 output is not on the native 0.25-degree grid")
        lon_ticks = (lon_ticks + 720) % 1440 - 720
        x_order, y_order = np.argsort(lon_ticks), np.argsort(lat_ticks)
        if not np.array_equal(lon_ticks[x_order], np.arange(-720, 720)) or not np.array_equal(
            lat_ticks[y_order], np.arange(-360, 361)
        ):
            raise ValueError("WW3 output does not have the expected global quarter-degree coverage")
        lon, lat = lon_ticks / 4, lat_ticks / 4
        clock = field["time"]
        units = f"hours since {init:%Y-%m-%d %H:%M:%S}"
        dates = nc.num2date(clock[:], clock.units, getattr(clock, "calendar", "standard"))
        if not np.array_equal(nc.date2num(dates, units, calendar=clock.calendar), cycle_leads):
            raise ValueError("WW3 output times do not match the forecast cycle")
        ocean = np.asarray(field["MAPSTA"][:])[np.ix_(y_order, x_order)] == 1
        target.mkdir(parents=True, exist_ok=False)

        def read(name, frame):
            return np.ma.filled(field[name][frame].astype(float), np.nan)[np.ix_(y_order, x_order)]

        for frame, lead in enumerate(cycle_leads):
            valid_time = (init + timedelta(hours=lead)).strftime("%Y-%m-%dT%H:%M:%SZ")
            name = f"step-{lead:03d}.json"
            frequency = read("fp", frame)
            period = np.divide(
                1, frequency, out=np.full(frequency.shape, np.nan), where=frequency > 0
            )
            height = read("hs", frame)
            if any(
                np.count_nonzero(ocean & hemisphere & (height > 0)) < 1000
                for hemisphere in (
                    (lon[x_order] >= 0)[None, :],
                    (lon[x_order] < 0)[None, :],
                    (lat[y_order] >= 0)[:, None],
                    (lat[y_order] < 0)[:, None],
                )
            ):
                raise ValueError("WW3 forecast is missing significant ocean coverage")
            data = {}
            for name_key, values in {
                "hs_cm": height * 100,
                "tp_s": period,
                "dir_deg": read("dir", frame) % 360,
                "u10_cms": read("uwnd", frame) * 100,
                "v10_cms": read("vwnd", frame) * 100,
            }.items():
                valid = (ocean & np.isfinite(values)).ravel()
                rounded = np.rint(values)
                if name_key == "dir_deg":
                    rounded %= 360
                data[name_key] = [
                    int(value) if present else None
                    for value, present in zip(rounded.ravel(), valid, strict=True)
                ]
            write_json(
                target / name,
                {"schema": 1, "grid": GRID, "valid_time": valid_time, "lead_h": lead, **data},
            )
            steps.append({"lead_h": lead, "valid_time": valid_time, "file": name})

    input_dir = target / "forcing-input"
    input_dir.mkdir()
    forcing_inputs = []
    for lead in LEADS:
        source = work / wind_name(init, lead)
        name = f"f{lead:03d}.json"
        forcing_inputs.append(name)
        write_json(
            input_dir / name,
            {
                "file": source.name,
                "sha256": provenance["wind_grib_sha256"][str(lead)],
                "encoding": "base64",
                "grib2": base64.b64encode(source.read_bytes()).decode("ascii"),
            },
        )

    write_json(
        target / "index.json",
        {
            "schema": 1,
            "model": MODEL,
            "arm": ARM,
            "run_init": cycle,
            "cycle": f"{init:%H}Z",
            "grid": GRID,
            "grid_label": GRID_LABEL,
            "steps": steps,
            "forcing": forcing,
            "forcing_inputs": forcing_inputs,
            "source": f"https://github.com/h0ffmann/ww3-gpu/tree/{revision}",
            "licence": "MIT + LGPL-3.0",
            "note": "WW3 global 0.25° wind-forced run with a 24 h calm spinup. Sea ice and currents are excluded.",
            "provenance": provenance,
        },
    )
    pointer = output / ".latest.json.tmp"
    write_json(
        pointer,
        {
            "schema": 1,
            "run_init": cycle,
            "generated": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "models": [
                {
                    "model": MODEL,
                    "arm": ARM,
                    "grid_label": GRID_LABEL,
                    "index": (relative / "index.json").as_posix(),
                }
            ],
        },
    )
    pointer.replace(output / "latest.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cycle", required=True, help="NOAA cycle in YYYY-MM-DDTHHZ form")
    parser.add_argument(
        "--ww3", required=True, type=Path, help="ww3-gpu checkout with WW3 initialized"
    )
    parser.add_argument("--ww3-bin", type=Path, help="compiled WW3 CUDA executables")
    parser.add_argument("--grid-data", type=Path, help="pinned ww3-regtest-data package")
    parser.add_argument("--work-dir", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path, help="global wave feed directory")
    parser.add_argument(
        "--supervised", action="store_true", help="owner is supervising the CUDA run"
    )
    parser.add_argument(
        "--export-only", action="store_true", help="export a completed case in --work-dir"
    )
    args = parser.parse_args()
    init = datetime.strptime(args.cycle, "%Y-%m-%dT%HZ").replace(tzinfo=UTC)
    if init.hour not in {0, 6, 12, 18}:
        parser.error("use a NOAA cycle hour of 00, 06, 12 or 18")
    if not args.export_only and args.grid_data is None:
        parser.error("--grid-data is required for a new model run")
    if not args.export_only and not args.supervised:
        parser.error("CUDA forecasting requires owner supervision")
    repo = args.ww3.resolve()
    binaries = (args.ww3_bin or repo / "build/ww3-gpu-cuda/ww3/bin").resolve()
    work = args.work_dir.resolve()
    if not args.export_only:
        subprocess.run(["nvidia-smi", "-L"], check=True)
        run_model(init, work, repo, binaries, args.grid_data.resolve())
    export(init, work, args.output.resolve(), repo, binaries)


if __name__ == "__main__":
    main()
