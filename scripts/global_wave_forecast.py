#!/usr/bin/env python3
"""Run and export a global Marola Wave cycle on the ww3-gpu CUDA backend."""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.request import Request, urlopen

import netCDF4 as nc
import numpy as np

MODEL = "ww3-gpu"


@dataclass(frozen=True)
class Mesh:
    arm: str
    label: str
    grid: dict
    stem: str
    files: tuple[str, ...]

    @property
    def namelist(self):
        return f"ww3_grid_{self.stem}.nml"

    @property
    def parameters(self):
        return f"namelists_{self.stem}.nml"


MESHES = {
    "0.25": Mesh(
        "global-0p25",
        "global · 0.25°",
        dict(type="structured", nx=1440, ny=721, lon0=-180, lat0=-90, dx=0.25, dy=0.25),
        "glo_15mxt",
        ("glo_15mxt.bot", "glo_15mxt.mask", "glo_15mxt.obs"),
    ),
    "1": Mesh(
        "global-1deg",
        "global · 1°",
        dict(type="structured", nx=360, ny=171, lon0=-180, lat0=-85, dx=1, dy=1),
        "glo_1deg",
        ("glo_1deg.depth", "glo_1deg.mask", "glo_1deg.obst"),
    ),
}
LEADS = range(6, 721, 6)
SPINUP_HOURS = 24
OUTPUT_LEADS = LEADS[SPINUP_HOURS // LEADS.step :]
GRID_CASE = Path("ww3_ufs1.1/input")
NOAA = "https://nomads.ncep.noaa.gov/pub/data/nccf/com/cfs/prod"


def wind_url(init):
    return f"{NOAA}/cfs.{init:%Y%m%d}/{init:%H}/time_grib_01/wnd10m.01.{init:%Y%m%d%H}.daily.grb2"


def download_wind(init, work):
    url = wind_url(init)
    with urlopen(url + ".idx", timeout=60) as response:
        rows = [line.split(":") for line in response.read().decode("ascii").splitlines()]
    expected = {(field, f"{lead} hour fcst") for lead in LEADS for field in ("UGRD", "VGRD")}
    found = set()
    end = 0
    for row, following in zip(rows, rows[1:], strict=False):
        key = (row[3], row[5])
        if key not in expected or row[4] != "10 m above ground":
            continue
        if key in found or row[2] != f"d={init:%Y%m%d%H}":
            raise ValueError("CFSv2 index has a duplicate frame or the wrong initialization")
        found.add(key)
        end = max(end, int(following[1]))
    if found != expected or not 0 < end <= 100_000_000:
        raise ValueError("CFSv2 index does not cover every six-hour wind frame through day 30")
    request = Request(url, headers={"Range": f"bytes=0-{end - 1}"})
    with urlopen(request, timeout=120) as response, (work / "cfs-wind.grib2").open("wb") as output:
        if not response.headers.get("Content-Range", "").startswith(f"bytes 0-{end - 1}/"):
            raise ValueError("CFSv2 returned the wrong GRIB byte range")
        shutil.copyfileobj(response, output)
        if output.tell() != end:
            raise ValueError("CFSv2 returned truncated winds")


def normalize_winds(init, work):
    # WW3's lat/lon forcing needs an equidistant grid. CFSv2 uses Gaussian latitudes.
    with (
        nc.Dataset(work / "cfs-native.nc") as source,
        nc.Dataset(work / "cfs-winds.nc", "w") as target,
    ):
        lat = np.asarray(source["latitude"][:])
        lon = np.asarray(source["longitude"][:])
        order = np.argsort(lat)
        if (
            lat.shape != (190,)
            or not np.all(np.diff(lat[order]) > 0)
            or not np.allclose(lat[order][[0, -1]], [-89.277, 89.277], atol=0.2)
            or lon.shape != (384,)
            or not np.allclose(lon, np.arange(384) * (360 / 384), atol=1e-4)
        ):
            raise ValueError("CFSv2 winds do not have the expected global Gaussian grid")
        clock = source["time"]
        calendar = getattr(clock, "calendar", "standard")
        dates = nc.num2date(clock[:], clock.units, calendar)
        units = f"hours since {init:%Y-%m-%d %H:%M:%S}"
        if not np.array_equal(nc.date2num(dates, units, calendar), list(LEADS)):
            raise ValueError("CFSv2 wind times do not match the requested forecast cycle")
        target_lat = np.arange(-90, 91)
        target_lon = np.arange(360)
        for name, values, unit in (
            ("time", LEADS, units),
            ("latitude", target_lat, "degrees_north"),
            ("longitude", target_lon, "degrees_east"),
        ):
            target.createDimension(name, len(values))
            coordinate = target.createVariable(name, "f8", (name,))
            coordinate.units = unit
            coordinate[:] = values
        dims = ("time", "latitude", "longitude")
        for name in ("u10", "v10"):
            variable = source[name]
            if variable.dimensions != dims:
                raise ValueError(f"CFSv2 {name} has an unexpected shape")
            out = target.createVariable(name, "f4", dims, fill_value=1e20)
            out.units = "m s-1"
            for frame in range(len(LEADS)):
                values = np.ma.filled(variable[frame], np.nan)
                if not np.isfinite(values).all():
                    raise ValueError(f"CFSv2 {name} has missing wind values")
                along_lon = np.stack(
                    [np.interp(target_lon, lon, row, period=360) for row in values]
                )
                out[frame] = np.stack(
                    [np.interp(target_lat, lat[order], col[order]) for col in along_lon.T], axis=1
                )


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


def run_model(init, work, repo, binaries, mesh, grid_data):
    work.mkdir(parents=True, exist_ok=False)
    inputs = repo / "WW3/regtests" / GRID_CASE
    data = inputs if mesh.arm == "global-1deg" else grid_data / "data_regtests" / GRID_CASE
    for name in mesh.files:
        shutil.copyfile(data / name, work / name)
    shutil.copyfile(inputs / mesh.parameters, work / mesh.parameters)
    grid = (inputs / mesh.namelist).read_text()
    (work / "ww3_grid.nml").write_text(grid.replace("../input/", ""))

    download_wind(init, work)
    start = (init + timedelta(hours=LEADS[0])).strftime("%Y%m%d %H%M%S")
    end = (init + timedelta(hours=LEADS[-1])).strftime("%Y%m%d %H%M%S")
    first_output = (init + timedelta(hours=OUTPUT_LEADS[0])).strftime("%Y%m%d %H%M%S")
    stride = LEADS.step * 3600
    (work / "ww3_prnc.nml").write_text(f"""&FORCING_NML
  FORCING%FIELD%WINDS = T
  FORCING%GRID%LATLON = T
  FORCING%TIMESTART = '{start}'
  FORCING%TIMESTOP = '{end}'
/
&FILE_NML
  FILE%FILENAME = 'cfs-winds.nc'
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
  DATE%FIELD = '{first_output}' '{stride}' '{end}'
/
""")
    (work / "ww3_ounf.nml").write_text(f"""&FIELD_NML
  FIELD%TIMESTART = '{first_output}'
  FIELD%TIMESTRIDE = '{stride}'
  FIELD%TIMECOUNT = '{len(OUTPUT_LEADS)}'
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
            "cfs-native.nc",
            "cfs-wind.grib2",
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


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, allow_nan=False, separators=(",", ":")) + "\n")


def export(init, work, output, repo, binaries, mesh):
    cycle = init.strftime("%Y-%m-%dT%HZ")
    relative = Path(cycle) / MODEL / mesh.arm
    target = output / relative
    forcing = {
        "source": "NOAA CFSv2",
        "cycle": cycle,
        "dataset": "CFSv2 control member 01, 6-hourly 10 m winds",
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
        "wind_archive": wind_url(init),
        "wind_grib_sha256": sha256(work / "cfs-wind.grib2"),
        "wind_regrid": "linear to a 1° global grid with periodic longitude",
        "grid_source": f"WW3/regtests/{GRID_CASE}/{mesh.namelist}",
        "grid_inputs_sha256": {
            name: sha256(work / name) for name in ("ww3_grid.nml", mesh.parameters, *mesh.files)
        },
    }

    steps = []
    with nc.Dataset(work / "ww3.field.nc") as field:
        lon = np.asarray(field["longitude"][:])
        lat = np.asarray(field["latitude"][:])
        # Recover the exact native coordinate lattice after NetCDF float32 export.
        scale = 1 / mesh.grid["dx"]
        lon_ticks, lat_ticks = np.rint(lon * scale), np.rint(lat * scale)
        if not np.allclose(lon * scale, lon_ticks, atol=1e-3, rtol=0) or not np.allclose(
            lat * scale, lat_ticks, atol=1e-3, rtol=0
        ):
            raise ValueError("WW3 output is not on the native spatial grid")
        half = mesh.grid["nx"] // 2
        north = mesh.grid["ny"] // 2
        lon_ticks = (lon_ticks + half) % (2 * half) - half
        x_order, y_order = np.argsort(lon_ticks), np.argsort(lat_ticks)
        if not np.array_equal(lon_ticks[x_order], np.arange(-half, half)) or not np.array_equal(
            lat_ticks[y_order], np.arange(-north, north + 1)
        ):
            raise ValueError("WW3 output does not have the expected global grid coverage")
        lon, lat = lon_ticks / scale, lat_ticks / scale
        clock = field["time"]
        units = f"hours since {init:%Y-%m-%d %H:%M:%S}"
        dates = nc.num2date(clock[:], clock.units, getattr(clock, "calendar", "standard"))
        if not np.array_equal(
            nc.date2num(dates, units, calendar=clock.calendar), list(OUTPUT_LEADS)
        ):
            raise ValueError("WW3 output times do not match the forecast cycle")
        ocean = np.asarray(field["MAPSTA"][:])[np.ix_(y_order, x_order)] == 1
        target.mkdir(parents=True, exist_ok=False)

        def read(name, frame):
            return np.ma.filled(field[name][frame].astype(float), np.nan)[np.ix_(y_order, x_order)]

        for frame, lead in enumerate(OUTPUT_LEADS):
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
                {"schema": 1, "grid": mesh.grid, "valid_time": valid_time, "lead_h": lead, **data},
            )
            steps.append({"lead_h": lead, "valid_time": valid_time, "file": name})

    write_json(
        target / "index.json",
        {
            "schema": 1,
            "model": MODEL,
            "arm": mesh.arm,
            "run_init": cycle,
            "cycle": f"{init:%H}Z",
            "grid": mesh.grid,
            "grid_label": mesh.label,
            "steps": steps,
            "forcing": forcing,
            "source": f"https://github.com/h0ffmann/ww3-gpu/tree/{revision}",
            "licence": "MIT + LGPL-3.0",
            "note": f"WW3 {mesh.label} wind-forced run with a 24 h calm spinup. CFSv2-forced subseasonal outlook. Sea ice and currents are excluded.",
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
                    "arm": mesh.arm,
                    "grid_label": mesh.label,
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
    parser.add_argument("--work-dir", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path, help="global wave feed directory")
    parser.add_argument(
        "--export-only", action="store_true", help="export a completed case in --work-dir"
    )
    parser.add_argument("--grid-data", type=Path)
    parser.add_argument("--resolution", choices=MESHES, default="1")
    args = parser.parse_args()
    mesh = MESHES[args.resolution]
    if args.resolution == "0.25" and not args.export_only and not args.grid_data:
        parser.error("--grid-data is required for native 0.25° preprocessing")
    init = datetime.strptime(args.cycle, "%Y-%m-%dT%HZ").replace(tzinfo=UTC)
    if init.hour not in {0, 6, 12, 18}:
        parser.error("use a NOAA cycle hour of 00, 06, 12 or 18")
    repo = args.ww3.resolve()
    binaries = (args.ww3_bin or repo / "build/ww3-gpu-cuda/ww3/bin").resolve()
    work = args.work_dir.resolve()
    if not args.export_only:
        run_model(init, work, repo, binaries, mesh, args.grid_data)
    export(init, work, args.output.resolve(), repo, binaries, mesh)


if __name__ == "__main__":
    main()
