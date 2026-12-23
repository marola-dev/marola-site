#!/usr/bin/env python3
"""Run and export a global Marola Wave cycle on the ww3-gpu CUDA backend."""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

import netCDF4 as nc
import numpy as np

MODEL = "ww3-gpu"
DEFAULT_PROPAGATION_BATCH_MIB = 8192
DEFAULT_SOURCE_TERM_BATCH_MIB = 1024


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
LEADS = range(6, 169, 6)
SPINUP_HOURS = 24
OUTPUT_LEADS = LEADS[SPINUP_HOURS // LEADS.step :]
GRID_CASE = Path("ww3_ufs1.1/input")
GFS_WIND_HOURS = (*range(6, 121), *range(123, 169, 3))


def gfs_url(init, lead):
    return (
        "https://noaa-gfs-bdp-pds.s3.amazonaws.com/"
        f"gfs.{init:%Y%m%d}/{init:%H}/atmos/gfs.t{init:%H}z.pgrb2.0p25.f{lead:03d}"
    )


def gfs_field(init, lead, fields, level):
    url = gfs_url(init, lead)
    with urlopen(url + ".idx", timeout=60) as response:
        rows = [line.split(":") for line in response.read().decode("ascii").splitlines()]
    ranges = {}
    expected_time = f"{lead} hour fcst" if lead else "anl"
    for row, following in zip(rows, rows[1:], strict=False):
        if row[3] in fields and row[4] == level:
            if row[2] != f"d={init:%Y%m%d%H}" or row[5] != expected_time or row[3] in ranges:
                raise ValueError(f"Unexpected GFS inventory for {url}")
            ranges[row[3]] = (int(row[1]), int(following[1]))
    if set(ranges) != set(fields):
        raise ValueError(f"Missing GFS fields at {url}")
    start = min(first for first, _ in ranges.values())
    stop = max(last for _, last in ranges.values())
    request = Request(url, headers={"Range": f"bytes={start}-{stop - 1}"})
    with urlopen(request, timeout=120) as response:
        if not response.headers.get("Content-Range", "").startswith(f"bytes {start}-{stop - 1}/"):
            raise ValueError(f"GFS returned the wrong byte range for {url}")
        data = response.read(stop - start + 1)
    if len(data) != stop - start:
        raise ValueError(f"GFS returned truncated data for {url}")
    return b"".join(data[first - start : last - start] for first, last in ranges.values())


def download_wind(init, work):
    def fetch(lead):
        for attempt in range(3):
            try:
                return gfs_field(init, lead, {"UGRD", "VGRD"}, "10 m above ground")
            except HTTPError as error:
                if error.code not in {429, 500, 502, 503, 504} or attempt == 2:
                    raise
            except (URLError, TimeoutError):
                if attempt == 2:
                    raise
            time.sleep(2**attempt)

    with ThreadPoolExecutor(max_workers=8) as pool, (work / "gfs-wind.grib2").open("wb") as output:
        for frame in pool.map(fetch, GFS_WIND_HOURS):
            output.write(frame)


def normalize_winds(init, work, mesh):
    # Reverse the GFS latitude axis for WW3. The 1° option uses coincident grid points.
    stride = 4 if mesh.arm == "global-1deg" else 1
    with (
        nc.Dataset(work / "gfs-native.nc") as source,
        nc.Dataset(work / "gfs-winds.nc", "w") as target,
    ):
        lat = np.arange(90, -90.25, -0.25)
        lon = np.arange(1440) / 4
        if not np.array_equal(source["latitude"][:], lat) or not np.array_equal(
            source["longitude"][:], lon
        ):
            raise ValueError("GFS winds do not match the expected global 0.25° grid")
        clock = source["time"]
        calendar = getattr(clock, "calendar", "standard")
        dates = nc.num2date(clock[:], clock.units, calendar)
        units = f"hours since {init:%Y-%m-%d %H:%M:%S}"
        if not np.array_equal(nc.date2num(dates, units, calendar), GFS_WIND_HOURS):
            raise ValueError("GFS wind times do not match the requested forecast cycle")
        target_lat = lat[::-stride]
        target_lon = lon[::stride]
        for name, values, unit in (
            ("time", GFS_WIND_HOURS, units),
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
                raise ValueError(f"GFS {name} has an unexpected shape")
            out = target.createVariable(name, "f4", dims, fill_value=1e20)
            out.units = "m s-1"
            for frame in range(len(GFS_WIND_HOURS)):
                values = np.ma.filled(variable[frame], np.nan)
                if not np.isfinite(values).all():
                    raise ValueError(f"GFS {name} has missing wind values")
                out[frame] = np.ascontiguousarray(values[::-stride, ::stride])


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


def prepare_native_grid(init, work, grid):
    # Limit the spatial propagation step at high latitudes and mask ice at initialization.
    (work / "ice.grib2").write_bytes(gfs_field(init, 0, {"ICEC"}, "surface"))
    subprocess.run(
        ["grib_to_netcdf", "-D", "NC_FLOAT", "-o", "ice.nc", "ice.grib2"],
        cwd=work,
        check=True,
    )
    with nc.Dataset(work / "ice.nc") as source:
        if not (
            np.allclose(source["latitude"][:], np.arange(90, -90.25, -0.25))
            and np.allclose(source["longitude"][:], np.arange(1440) / 4)
        ):
            raise ValueError("GFS sea ice does not match the native WW3 grid")
        concentration = np.ma.filled(source["siconc"][0], 0)[::-1]
    mask_path = work / "glo_15mxt.mask"
    mask = np.loadtxt(mask_path, dtype=int)
    mask[concentration >= 0.15] = 0
    np.savetxt(mask_path, mask, fmt="%d")
    grid, changes = re.subn(r"(DTXY\s*=\s*)450\.", r"\g<1>110.", grid)
    if changes != 1:
        raise ValueError("Unexpected native-grid propagation timestep")
    return grid


@contextmanager
def timed_stage(timings, name):
    start = time.perf_counter()
    try:
        yield
    finally:
        timings[name] = round(time.perf_counter() - start, 3)
        print(f"{name}: {timings[name]:.3f} s", flush=True)


def run_model(init, work, repo, binaries, mesh, grid_data, timings, gpu_batches):
    work.mkdir(parents=True, exist_ok=False)
    inputs = repo / "WW3/regtests" / GRID_CASE
    data = inputs if mesh.arm == "global-1deg" else grid_data / "data_regtests" / GRID_CASE
    for name in mesh.files:
        shutil.copyfile(data / name, work / name)
    shutil.copyfile(inputs / mesh.parameters, work / mesh.parameters)
    grid = (inputs / mesh.namelist).read_text()
    if mesh.arm == "global-0p25":
        with timed_stage(timings, "sea_ice_and_mask"):
            grid = prepare_native_grid(init, work, grid)
    (work / "ww3_grid.nml").write_text(grid.replace("../input/", ""))

    with timed_stage(timings, "wind_download"):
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
  FILE%FILENAME = 'gfs-winds.nc'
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
        "WW_KOKKOS_XYP3_TEAM": str(gpu_batches["xyp3_team"]),
        "WW_KOKKOS_METOCEAN_714": "1",
        "WW_KOKKOS_TIMERS": "1",
        "WW_KOKKOS_STRICT": "1",
        "WW_KOKKOS_VA_RESIDENT": "1",
        "WW_KOKKOS_VA_COUNT": "1",
        "WW_KOKKOS_VA_POISON": "1",
        "WW_KOKKOS_PROP3_COUNT": "1",
        "WW_KOKKOS_SRCE_COUNT": "1",
        "WW_KOKKOS_OUTG_COUNT": "1",
        "WW_KOKKOS_PROP3_BATCH_MIB": str(gpu_batches["propagation_mib"]),
        "WW_KOKKOS_SRCE_BATCH_MIB": str(gpu_batches["source_terms_mib"]),
    }
    write_json(work / "gpu-batches.json", gpu_batches)
    commands = {
        "ecCodes": [
            "grib_to_netcdf",
            "-D",
            "NC_FLOAT",
            "-o",
            "gfs-native.nc",
            "gfs-wind.grib2",
        ],
        "ww3_grid": [binaries / "ww3_grid"],
        "ww3_prnc": [binaries / "ww3_prnc"],
        "ww3_shel": [binaries / "ww3_shel"],
        "ww3_ounf": [binaries / "ww3_ounf"],
    }
    for name, command in commands.items():
        print(f"Running {name}, log at {work / (name + '.out')}", flush=True)
        with timed_stage(timings, name), (work / f"{name}.out").open("w") as log:
            subprocess.run(
                command,
                cwd=work,
                env=resident_env if name == "ww3_shel" else env,
                check=True,
                stdout=log,
                stderr=subprocess.STDOUT,
            )
        if name == "ecCodes":
            with timed_stage(timings, "wind_normalization"):
                normalize_winds(init, work, mesh)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, allow_nan=False, separators=(",", ":")) + "\n")


def export(init, work, output, repo, binaries, mesh, timings):
    export_start = time.perf_counter()
    cycle = init.strftime("%Y-%m-%dT%HZ")
    relative = Path(cycle) / MODEL / mesh.arm
    target = output / relative
    forcing = {
        "source": "NOAA GFS",
        "cycle": cycle,
        "dataset": "GFS 0.25° 10 m winds, hourly through +120 h and three-hourly through +168 h",
        "wind_level": "10 m",
    }
    revision = subprocess.check_output(["git", "-C", repo, "rev-parse", "HEAD"], text=True).strip()
    ww3_revision = subprocess.check_output(
        ["git", "-C", repo / "WW3-kokkos", "rev-parse", "HEAD"], text=True
    ).strip()
    provenance = {
        "ww3_revision": ww3_revision,
        "backend": "ww3-gpu CUDA resident",
        "resident_counters": resident_evidence(work),
        "ww3_shel_sha256": sha256(binaries / "ww3_shel"),
        "spinup_hours": SPINUP_HOURS,
        "wind_archive": gfs_url(init, 6).rsplit(".f006", 1)[0],
        "wind_grib_sha256": sha256(work / "gfs-wind.grib2"),
        "wind_regrid": "native 0.25° grid"
        if mesh.arm == "global-0p25"
        else "subsampled to coincident 1° points",
        "grid_source": f"WW3/regtests/{GRID_CASE}/{mesh.namelist}",
        "grid_inputs_sha256": {
            name: sha256(work / name) for name in ("ww3_grid.nml", mesh.parameters, *mesh.files)
        },
    }

    if mesh.arm == "global-0p25":
        provenance.update(
            spectrum={"nk": 50, "nth": 36, "xfr": 1.07, "freq1": 0.035},
            propagation_step_s=110,
            ice_mask_threshold=0.15,
            ice_grib_sha256=sha256(work / "ice.grib2"),
        )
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

    timings["map_export"] = round(time.perf_counter() - export_start, 3)
    provenance["stage_wall_seconds"] = timings
    batch_path = work / "gpu-batches.json"
    if batch_path.is_file():
        provenance["gpu_batches"] = json.loads(batch_path.read_text())
    print(f"map_export: {timings['map_export']:.3f} s", flush=True)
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
            "note": f"WW3 {mesh.label} wind-forced run with a 24 h calm spinup. NOAA GFS wind forcing. Native grid uses a fixed initialization sea-ice mask. Currents are excluded.",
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


def positive_mib(value):
    try:
        amount = int(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("enter a positive integer in MiB") from error
    if amount <= 0:
        raise argparse.ArgumentTypeError("enter a positive integer in MiB")
    return amount


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cycle", required=True, help="NOAA cycle in YYYY-MM-DDTHHZ form")
    parser.add_argument(
        "--ww3",
        required=True,
        type=Path,
        help="ww3-gpu checkout with WW3 and WW3-kokkos initialized",
    )
    parser.add_argument("--ww3-bin", type=Path, help="compiled WW3 CUDA executables")
    parser.add_argument("--work-dir", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path, help="global wave feed directory")
    parser.add_argument(
        "--export-only", action="store_true", help="export a completed case in --work-dir"
    )
    parser.add_argument("--grid-data", type=Path)
    parser.add_argument("--resolution", choices=MESHES, default="1")
    parser.add_argument(
        "--propagation-batch-mib",
        type=positive_mib,
        default=os.environ.get("WW_KOKKOS_PROP3_BATCH_MIB") or DEFAULT_PROPAGATION_BATCH_MIB,
        help="GPU propagation batch cap in MiB (default: 8192)",
    )
    parser.add_argument(
        "--source-term-batch-mib",
        type=positive_mib,
        default=os.environ.get("WW_KOKKOS_SRCE_BATCH_MIB") or DEFAULT_SOURCE_TERM_BATCH_MIB,
        help="GPU source-term batch cap in MiB (default: 1024)",
    )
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
    timings = {}
    if not args.export_only:
        gpu_batches = {
            "propagation_mib": args.propagation_batch_mib,
            "source_terms_mib": args.source_term_batch_mib,
            "xyp3_team": 256,
        }
        run_model(init, work, repo, binaries, mesh, args.grid_data, timings, gpu_batches)
    export(init, work, args.output.resolve(), repo, binaries, mesh, timings)


if __name__ == "__main__":
    main()
