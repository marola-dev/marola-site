# Marola Wave operations and benchmarks

Marola Wave solves WAVEWATCH III on a native 0.25° global grid with 50 frequencies and 36 directions. The seven-day forecast uses NOAA GFS 0.25° winds at 10 m above ground. WW3 starts at +6 h with a 24-hour calm spin-up. The map receives 24 six-hourly fields from +30 h through +168 h.

GFS winds are hourly through +120 h and three-hourly thereafter. The runner checks the initialization, lead, and grid of each input and records the wind GRIB checksum. The native run masks sea ice using the matching GFS analysis and a 15% concentration threshold. The spatial propagation timestep is 110 seconds.

## CI and publication

1. [Pull request CI](../.github/workflows/ci.yml) checks Python, Haskell, Elm, and the packaged site. The PR checks run without a CUDA forecast job.
2. [The forecast workflow](../.github/workflows/waves-global.yml) requests an hourly check. When piabrota3 picks up the job, it checks 00, 06, 12 and 18 UTC slots newest first, up to 24 hours back. It runs only the newest unpublished cycle with both 10 m wind components at +168 h. Earlier missed slots are skipped. Use manual dispatch for an explicit backfill.
3. The self-hosted runner on piabrota3 builds pinned WW3 binaries, fetches GFS data, solves on the GPU, and uploads the forecast feed. Forecast jobs are serialized.
4. Piabrota2 downloads the artifact, validates its grid and leads, and archives it in the `marola-wave` MLflow experiment. It publishes the forecast after the archive completes. Check the [public manifest](https://marola.dev/waves/global/latest.json) and the [MLflow catalog guide](forecast-mlflow.md).

## Runtime on piabrota3

Piabrota3 has an Intel Core i9-14900 and an NVIDIA GeForce RTX 4090 with 24 GiB VRAM. Timings below are single runs. Sustaining four cycles daily requires the runner to complete a cycle every six hours, including input preparation, export, and publication. Measure that separately from the time a job spends waiting for GFS or for a runner.

| Cycle (UTC) | Global grid | Spectrum | Horizon | Compute and export | Through publication and verification |
|---|---|---|---:|---:|---:|
| 2026-12-22 06:00 | 0.25° native | 24 frequencies × 12 directions | 15 days | 2h 08m 10s | 2h 13m 10s |
| 2026-12-22 18:00 | 0.25° native | 50 frequencies × 36 directions | 7 days | Canceled after about one hour of solver time | No publication |
| 2026-12-23 12:00 | 0.25° native | 50 frequencies × 36 directions | 7 days | 1h 34m 12s including input preparation | Local test only |

The 15-day row records an earlier experiment with CFSv2 winds and a smaller spectrum.
The original seven-day attempt was canceled. A subsequent [optimized replay](https://github.com/h0ffmann/ww3-gpu/blob/v1.0.1/notebooks/profiling/marola-rtx4090.tsv) of the same prepared winds took 5,664.971 s in the solver and 21.747 s for conversion and map export. Peak solver memory was 16,820 MiB. This single local replay excludes wind preparation, upload and publication.

### Seven-day test with ww3-gpu 1.0.1

On December 23 the runner used freshly downloaded GFS winds and sea ice. The time
from local launch to the final manifest was 5,652.25 s. That leaves about 4 h 26 min
in a six-hour slot before queueing, compilation and publication. Four starts per day
fit this compute budget. Sustained delivery still needs repeated operational cycles.

| Stage | Wall seconds | Work |
|---|---:|---|
| Sea ice and mask | 1.697 | Fetch and decode the analysis and prepare the mask |
| Wind download | 31.798 | Fetch both 10 m wind components at 131 times |
| GRIB decode | 4.037 | Convert fields to NetCDF |
| Wind normalization | 0.615 | Verify time, grid and latitude order |
| `ww3_grid` | 8.348 | Prepare the model grid |
| `ww3_prnc` | 6.299 | Convert winds to WW3 forcing |
| `ww3_shel` | 5,576.570 | Integrate from +6 to +168 hours |
| `ww3_ounf` | 7.303 | Convert native output to NetCDF |
| Map export | 13.422 | Serialize 24 fields |
| Build and publication | Unmeasured | Reused the CUDA build. No transfer to MLflow or the public site in this test. |

The forecast index records monotonic timings in `provenance.stage_wall_seconds`.
The local total includes setup outside those stages. The solver peaked at
16,826 MiB sampled every two seconds. Maximum sampled temperatures were 64 °C
on the GPU and 87 °C on the CPU.

| Solver component | Calls | Call time (s) | Kernel time within calls (s) |
|---|---:|---:|---:|
| XYP3 | 324 | 2,651.631 | 2,557.523 |
| KTP3 | 648 | 1,531.290 | 1,338.816 |
| SRCE | 325 | 1,352.537 | 1,247.939 |
| OUTG | 24 | 1.058 | 0.484 |

Each field had 563,260 sea points on the 1,440 × 721 grid. This count varies
with the ice mask. Checks covered all 24 valid times, the five data arrays and
five locations offshore from Brazil. The wrapper exited with status 143 after
the manifest was written. A separate export with the corrected WW3-kokkos
revision completed successfully and reproduced all 24 field files byte for byte.

## Reproduce a cycle

For an operational rerun, a repository admin can dispatch the workflow on the default branch. Choose a UTC cycle with inputs still available and avoid replacing a published cycle.

```sh
gh workflow run waves-global.yml -f cycle=YYYY-MM-DDTHHZ -f resolution=0.25
gh run list --workflow waves-global.yml
```

For a local benchmark, use a CUDA-capable Linux device with a working NVIDIA driver, Nix, and enough storage for the GRIB, NetCDF, model, and forecast artifacts. From the repository root, prepare the pinned WW3 checkout using the revision and submodule commands in the workflow, then run the same job locally:

```sh
export WW3_CHECKOUT=/absolute/path/to/ww3-gpu
export MAROLA_WAVE_CYCLE=YYYY-MM-DDTHHZ
export MAROLA_WAVE_CASE="$(mktemp -d)"
nix develop "path:$WW3_CHECKOUT/picasso/labs/pratico#cuda" --command bash -euo pipefail -c '
  WW3GPU_SWITCH=switch_lab_ompg "$WW3_CHECKOUT/scripts/ww3-gpu.sh" \
    --ww3-gpu smoke --gpu --kokkos resident --build-only
  grid_data=$(nix build "path:$WW3_CHECKOUT/picasso/labs/pratico#ww3-regtest-data" --no-link --print-out-paths)
  time python3 scripts/global_wave_forecast.py --cycle "$MAROLA_WAVE_CYCLE" \
    --resolution 0.25 --grid-data "$grid_data" --ww3 "$WW3_CHECKOUT" \
    --work-dir "$MAROLA_WAVE_CASE/run" --output "$MAROLA_WAVE_CASE/feed"
'
```

Keep the hardware, WW3 revision, wind checksum, solver time, total time, and peak GPU memory with the result. Check the index for the expected cycle and all 24 leads. After operational publication, compare the public index and forecast fields with the files in the MLflow archive. Exact historical replay requires the original GFS inputs once NOAA rotates the cycle out of its live archive.

### GPU tuning without changing the forecast

The workflow pins [ww3-gpu 1.0.1](https://github.com/h0ffmann/ww3-gpu/releases/tag/v1.0.1).
Marola sets propagation and source-term caps of 8,192 and 1,024 MiB on the RTX 4090,
with 256 threads per XYP3 team and MetOcean 7.14 compatibility enabled. XYP3
partitions eligible rows while preserving accumulation order. The full 50 × 36
spectrum stays unchanged. The runner records the WW3-kokkos solver revision
separately from the WW3-GPU release and enables kernel timers.

Copy a prepared case into separate working directories outside the active run.
Keep identical grid, wind, start and end times, and output times in each copy.
Use the same pinned binary and resident settings. Run the baseline first, then
try one variable at a time in the `ww3_shel` process environment:

| Trial | Override | What to compare |
|---|---|---|
| Baseline | No batch overrides | Solver wall time and peak VRAM |
| Larger propagation batch | `WW_KOKKOS_PROP3_BATCH_MIB=4096` | Wall time, propagation launch counts, output bytes |
| Larger source-term batch | `WW_KOKKOS_SRCE_BATCH_MIB=1024` | Wall time, source-term launch counts, output bytes |

Run these trials serially on the same device and compare forecast output hashes.
Use `nvidia-smi` to record peak device memory. Leave room for the model's other
allocations and any workloads that share the GPU.

#### Set batch limits in the forecast runner

The defaults are defined near the top of [the Python runner](../scripts/global_wave_forecast.py).
Pass `--propagation-batch-mib 4096 --source-term-batch-mib 1024` to override them
for one run. Alternatively, set `WW_KOKKOS_PROP3_BATCH_MIB` and
`WW_KOKKOS_SRCE_BATCH_MIB` in the environment. CLI flags take priority.
For scheduled runs, set GitHub Actions repository variables with those same
names. Unset variables use 8,192 MiB for propagation and 1,024 MiB for source terms.

Both values are positive integers in MiB. They cap work batches rather than
the entire GPU allocation. The forecast index records the actual configuration
under `provenance.gpu_batches`.

#### Measured batch comparison

[WW3-GPU #512](https://github.com/h0ffmann/ww3-gpu/issues/512) was reproduced
on piabrota3 on December 23, 2026. Each trial started from the same prepared
GFS case, used the same CUDA executable and namelist, and simulated one hour.
The mesh was native global 0.25° and the spectrum had 50 frequencies and 36
directions. Only the two batch caps varied.

| Trial | Propagation cap | Source-term cap | Solver wall time | Peak solver VRAM | XYP3 / KTP3 / SRCE launches |
|---|---:|---:|---:|---:|---:|
| Baseline | 1,024 MiB | 512 MiB | 759.775 s | 6,786 MiB | 180 / 100 / 519 |
| Larger batches | 4,096 MiB | 1,024 MiB | 257.586 s | 11,670 MiB | 44 / 28 / 261 |

The larger batches were 2.95× faster and increased sampled peak solver VRAM by
4,884 MiB. VRAM was sampled every 250 ms by process ID. The two 15,404,310-byte
`out_grd.ww3` files matched byte for byte and had SHA-256
`71d8f823211da9e0b345ba5f7aee8118cead5dfb9e2055b3a57cbd2029b0ae56`.
This short trial does not establish sustained seven-day runtime or the
contribution of each cap independently.


With the 1.0.1 row partition and 8,192/1,024 MiB caps, the same one-hour test took
97.745 s and peaked at 16,312 MiB. It produced the same SHA-256 above.
This trial changes both scheduling and batch size.
