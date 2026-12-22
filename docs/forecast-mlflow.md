# Operational forecast tracking in MLflow

MLflow is the operator's catalog for Marola forecasts. The map serves the newest
validated cycle through its existing data endpoint. On piabrota2, PostgreSQL
holds the run metadata and MLflow's artifact store holds the forecast payloads.

## Find and download a cycle

From an SSH tunnel to the MLflow UI, open **Experiments → marola-wave → Runs**
for waves or **marola-wind → Runs** for wind. Select a run and use **Artifacts**
to download its data. Forecast verification against observations belongs in a
separate evaluation job that references the forecast run.

New run names follow `YYYY-MM-DD-cycleN-resolution-span`, for example
`2026-12-22-cycle1-1deg-30d`. The date and cycle use the model initialization
in UTC. Cycle 1 is 00:00 UTC, cycle 2 is 06:00, cycle 3 is 12:00, and cycle 4 is
18:00. The span is the maximum forecast lead. The current wind product covers
24 hourly steps from +9 h through +32 h, so its run name ends in `32h`.

| Field | Meaning |
| --- | --- |
| `forecast.product`, `forecast.domain`, `forecast.kind` | Filter operational wave or wind runs |
| `forecast.run_init`, `forecast.cycle` | Model cycle and UTC initialization |
| `forecast.grid`, `forecast.span` | Nominal grid spacing and maximum lead |
| `forecast.archive_format` | Wave download layout for replay and migration |
| `wave_cycle`, `forecast.cycle_key` | Immutable wave and wind publisher lookup keys |
| `forecast_first_valid_utc`, `forecast_last_valid_utc`, `forecast_lead_count` | Exact valid-time coverage logged for waves |

A new global wave run has two artifacts. `index.json` is a small readable
manifest of the available leads and provenance. `forecast.json.gz` contains
the complete cycle in one download. Decompress it and read the `files` object
to access the original forecast documents by relative path. The
`json-gzip-v1` format has schema version 1. Existing wave runs retain their
original paths and remain readable on replay. Archive downloads should be
opened by file key or extracted using a reader that rejects traversal paths.

## Operate the catalog

- Use `FINISHED` as the archive completeness check. The publisher advances
  the live wave manifest after MLflow has recorded the complete cycle.
- Track scheduled cycles as expected slots. Compare the latest producer result,
  newest finished archive run, and live manifest. Process older arrivals into
  the archive without moving the live pointer backward.
- Keep immutable historical run IDs. Any future metadata backfill should begin
  with a dry run over finished runs, derive names and tags from the archived
  indices, and update only metadata. Report unparseable legacy records.
- Track disk usage for both MLflow artifacts and the public data directory.
  Back up the PostgreSQL database with its corresponding artifact store.
  Validate a restore by matching several run IDs, timestamps, and files.
- Keep the public latest cycle and enough previous cycles for clients with
  open maps. Set archive retention from measured bytes per day and an explicit
  storage budget. Introduce dry-run pruning and a manifest/restore check
  before deleting historical data.

## Hindcasts and verification

Keep observational verification separate from publication. Score matched buoy
observations by valid time, lead bin and observation station. Store the dataset
version and the forecast run ID with each evaluation. Report sample counts,
bias and MAE for significant wave height and wind speed, and circular error for
directions. Missing observations should appear as missing coverage.

Record retrospective runs in a dedicated experiment with a forecast kind and
explicit forcing provenance. Reproduce historical forecasts using archived
inputs available at initialization. Record reanalysis-forced hindcasts as their
own kind. Save initialization, forcing dataset and version, grid, model/config
revision, observation version and evaluation window. Match quality-controlled
observations at the same location and valid time and report results by forecast
lead and region.

NOAA's [WAVEWATCH III validation](https://polar.ncep.noaa.gov/waves/validation.shtml)
describes station and time matching for both hindcasts and forecasts. Its
[30-year wave hindcast validation](https://www.sciencedirect.com/science/article/abs/pii/S1463500312001047)
uses reanalysis winds and compares model output with buoys and altimetry.
Brazil's [PNBOIA](https://www.marinha.mil.br/chm/dados-do-goos-brasil/pnboia)
provides coastal wave and wind observations for local verification.

## Native 0.25° rollout

A native 0.25° global WW3 run uses roughly 17 times as many cells as the current
1° feed. Reuse the native grid inputs already shown in [Marola's 0.25° prototype](https://github.com/marola-dev/marola-site/pull/321)
and keep the 30-day forcing. A true resolution increase requires solving on
that grid. Before enabling four daily runs, verify the full +720 h solve on
piabrota3, its peak GPU memory and wall time, a working ingest on piabrota2,
browser performance, and storage growth. Measure artifact compression and
archive replay too. Benchmark a chunked NetCDF artifact for the finer grid so
readers can access subsets without loading the whole cycle. If the complete
cycle exceeds six hours on the runner, the
four-cycle cadence requires additional compute or another agreed tradeoff.

## Public examples

- Amsterdam Data Collective logs North Sea significant-wave and swell-height
  model training in MLflow and scores the forecasts with an external evaluator.
  [Europlatform wave height model](https://huggingface.co/FeyisayoOlalere/wave-prediction-submission).
- A study on NOAA buoy wave heights uses MLflow experiments by algorithm and
  tests them across different buoy configurations.
  [NDBC spatial modeling](https://github.com/simonsanvil/ndbc-spatial-modeling).
- The CAISO wind-energy forecast project logs model runs and hyperparameter
  trials in MLflow and makes the experiment results downloadable.
  [CAISO wind energy forecast](https://github.com/flrs/caiso_wind_forecast).
- ECMWF's Anemoi presentation describes connecting MLflow to established
  meteorological evaluation tools.
  [Anemoi MLflow tracking documentation](https://anemoi.readthedocs.io/projects/training/en/latest/user-guide/tracking.html).
  [ECMWF operational weather forecasting talk](https://pycon.de/archive/2025/talks/going-global-taking-code-from-research-to-operational-open-ecosystem-for-ai-weather-forecasting/).
