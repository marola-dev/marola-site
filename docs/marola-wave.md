# Marola Wave operations and benchmarks

Marola Wave solves WAVEWATCH III on a native 0.25° global grid with 50 frequencies and 36 directions. The seven-day forecast uses NOAA GFS 0.25° winds at 10 m above ground. WW3 starts at +6 h with a 24-hour calm spin-up. The map receives 24 six-hourly fields from +30 h through +168 h.

GFS winds are hourly through +120 h and three-hourly thereafter. The runner checks the initialization, lead, and grid of each input and records the wind GRIB checksum. The native run masks sea ice using the matching GFS analysis and a 15% concentration threshold. The spatial propagation timestep is 110 seconds.

## CI and publication

1. [Pull request CI](../.github/workflows/ci.yml) checks Python, Haskell, Elm, and the packaged site. The PR checks run without a CUDA forecast job.
2. [The forecast workflow](../.github/workflows/waves-global.yml) polls hourly for the next available UTC cycle. The cycle slots are 00, 06, 12, and 18 UTC. It catches up in order within the one-day lookback.
3. The self-hosted runner on piabrota3 builds pinned WW3 binaries, fetches GFS data, solves on the GPU, and uploads the forecast feed. Forecast jobs are serialized.
4. Piabrota2 downloads the artifact, validates its grid and leads, and archives it in the `marola-wave` MLflow experiment. It publishes the forecast after the archive completes. Check the [public manifest](https://marola.dev/waves/global/latest.json) and the [MLflow catalog guide](forecast-mlflow.md).

## Runtime on piabrota3

Piabrota3 has an Intel Core i9-14900 and an NVIDIA GeForce RTX 4090 with 24 GiB VRAM. Timings below are single runs. Sustaining four cycles daily requires the runner to complete a cycle every six hours, including input preparation, export, and publication. Measure that separately from the time a job spends waiting for GFS or for a runner.

| Cycle (UTC) | Global grid | Spectrum | Horizon | Compute and export | Through publication and verification |
|---|---|---|---:|---:|---:|
| 2026-12-22 06:00 | 0.25° native | 24 frequencies × 12 directions | 15 days | 2h 08m 10s | 2h 13m 10s |
| 2026-12-22 18:00 | 0.25° native | 50 frequencies × 36 directions | 7 days | In progress | Pending |

The 15-day row records an earlier experiment with CFSv2 winds and a smaller spectrum. Use the seven-day row to assess the current configuration.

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
