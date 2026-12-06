# Development

## Updating the app image

Put the new jvm tag and its digest in [`marola-image`](https://github.com/marola-dev/marola-site/blob/main/marola-image) (the tag is
`jvm-<short sha>` from the app's `docker.yml`; `docker buildx imagetools inspect <ref>` prints the
digest), then run `just board-schema --update` and commit both files together. `board-schema.yml`
fails a PR whose vendored schema differs from the image's, and `ci.yml`'s `static` job checks the
page against the vendored copy. The jvm image is required: the schema is read out of
`/app/marola.jar`, which the native image does not have. A board schema change in the app is two
PRs: the app's first, then this bump.

## The build and deploy (on piabrota2, not GitHub Actions)

marola.dev and marola.piabrota.art are served by piabrota2, a Hostinger KVM 4 VPS in Brazil (`187.41.117.18`), as NixOS
systemd units in [piabrota/nix-os](https://github.com/piabrota/nix-os) (`marola-site.nix`, its
`docs/MAROLA-SITE.md`): the new site's server at the commit nix-os pins, behind nginx with Let's
Encrypt, and no Cloudflare. They replaced `site.yml`, its self-hosted runner and the Cloudflare
Worker. Nothing here runs them: a merge in nix-os deploys them, and a change here reaches the site
when nix-os moves its pin (`scripts/pins.py one marola-site` there). `dispatch-pin.yml` sends that
pin a `repository_dispatch` of type `marola-site-main` on every push to main that changes what the
site builds and serves (`front/`, `back/`, `site/`, `nix/` and the two build scripts), so a UI merge
starts the pin at once; the pin's own 20-minute look is what catches a dispatch that did not go
through, and it applies the same list, so a docs or workflow merge is never pinned. It
signs as nix-os's ops bot, so this repo carries that app's id and key as `OPS_BOT_APP_ID` and
`OPS_BOT_KEY`, and skips itself while they are unset.

`marola-boards-build` runs four times a day (01, 07, 13, 19 UTC) and on every nix-os deploy that
moves the app image: the image this repo pins in `marola-image` (or the one nix-os overrides),
`--site` over `site/areas.json` of the pinned commit, with podman, into the server's board folder.
INEA (Rio) and INEMA (Bahia) answer only Brazilian addresses, and the box is in Brazil, so no proxy.
Two tries; an area it did not build keeps its old boards. nix-os's `marola-boards.yml` fails when a
board on either name is older than 12 hours.

The legacy page (`site/static`) is no longer deployed anywhere.

### Beach lists and Overpass

The app keeps each area's beach list in `site/beaches/<lat>_<lon>_r<radius>_n<limit>.json` and asks
Overpass only for an area without one, writing the file when the query succeeds. The box keeps that
directory between builds, so once every area has a list the build no longer depends on the public
Overpass mirrors, whose timeouts used to fail whole builds (#63). Trails still come from Overpass,
but a failure there only leaves them off the board. A list refreshes when its area's `lat`, `lon`,
`radius_km` or `beach_limit` changes (that is the file name). OSM beaches change over years, not
hours.

Paraná's list is committed: `site/beaches/m25.5345_m48.3107_r70.0_n80.json` carries the 46 named
beaches of the whole state, from the coast to Foz do Iguaçu and Primeiro de Maio. The area's centre
and `radius_km` stay on the coast so its deep base-map box is the Litoral, not a 900 km square at
zoom 15; the committed list is what puts the interior's beaches on the board. The file is a
snapshot, not a radius query: a later `just beaches-refresh` in a marola-app checkout for this key
would replace it with a 70 km list, so refresh it by hand with a state-wide Overpass `natural=beach` query or keep the
committed one.

`just site-build` builds the same boards on any machine in Brazil.

### Figures

`docs/archify/*.json` are the sources of the HTML diagrams the about page links: the repository map
(`/architecture`), the data flow (`/data-flow`), a study's way (`/studies-flow`), the deploy
(`/deploy-flow`) and the development flow (`/develop-flow`). `just figures` fetches the pinned
Archify (`v3.0.1`, never a submodule), draws each source into `.tmp/figures/`, and runs
`scripts/archify_figures.py`, which removes Archify's toolbar and scripts, moves its styles to
`site/figures/archify.css` and writes the pages to `site/figures/`. The pages are committed; the
site build copies them to `dist/`, and the server's static fallback serves `/architecture` from
`architecture.html` on both marola.dev and piabrota.art. The pages carry no script and no inline
style, so the site's CSP applies to them unchanged. Edit the JSON, not the HTML; `just figures`
needs the network and is never part of the Nix build.

### Crawl files and metadata

`site/static/robots.txt` (everyone allowed, names the sitemap) and `humans.txt` (written by
`scripts/members_build.py` from the same pinned `MEMBERS.md` as `members.html`) are committed.
`scripts/site_meta.py site/dist` writes the rest at build time: `llms.txt` (the site, every page,
one data link per area in `site/areas.json`, and the docs' own
[llms.txt](https://docs.marola.dev/llms.txt)), `sitemap.xml` (the five indexable pages with their
`hreflang` alternates; `contact.html` carries `noindex`), `.well-known/security.txt` (RFC 9116,
`Expires` 364 days after the build) and `board.schema.json`. A site not rebuilt for a year serves
an expired `security.txt`, and the health check says so.

### Crawlers and visitor counts

`robots.txt` and `llms.txt` are served as written: no edge rewrites them and no edge blocks a
crawler. There is no visitor count since the move off Cloudflare (its zone analytics, #128); the page
adds no analytics of its own (#176 holds that decision).

## The `site-data` branch layout

An orphan branch, never deployed by the workflows that write it: `coverage/` and `smoke/` (the
app's CI and `docker-smoke.yml`), `stats/` (the umbrella). Each writer pushes with
`scripts/site-data-push.sh` (retries on a rejected push, replaying its one commit onto the new
tip) and then sends `repository_dispatch: site-data-updated`, which nothing listens to any more. A directory missing from the branch just means no panel for it;
a missing branch means none of the three.

## Wave forecasts (MIP-0093)

`waves/global/latest.json` is the Marola Wave feed. It points to a genuine global
WW3 forecast exported under `waves/global/<run_init>/ww3-gpu/global-0p25/`. Each
step holds significant wave height, period and incoming direction on a periodic
0.25° structured grid spanning both hemispheres and all longitudes. The global feed
can advance independently of the regional comparison.

`waves/latest.json` is the regional comparison feed for NOAA GFS-Wave, the
difference layer and the agreement scores. Its `structured` Marola WW3 arm and
`gsouth.0p25` NOAA arm must agree on the regional grid, GFS forcing and valid
times. The scorecard lives at `waves/<run_init>/scores.json`.

Each arm has an `index.json` and one `step-<lead>.json` per forecast time. Fields
include `hs_cm`, `tp_s`, `dir_deg` (the direction waves come from),
`u10_cms` and `v10_cms`. Structured grids give the southwest cell centre
`{lon0, lat0}`, increments `{dx, dy}` and dimensions `{nx, ny}`. Values are
row-major, west to east and south to north. The schema also supports unstructured
point lists.

### Produce, archive and publish

Dispatch the **Global Marola Wave forecast** workflow on the default branch with
a NOAA 00 UTC cycle such as `2026-12-05T00Z`. The owner confirms supervision
with the dispatch input `supervise_cuda`. The forecast runs on `piabrota3` using
the pinned ww3-gpu CUDA build and the resident Kokkos preset. Export requires
positive counters for resident source terms, propagation and field output.
The first 24 hours spin up the model with NOAA's native 0.25° GFS winds.
The model uses the pinned WW3 quarter-degree global bathymetry, mask and obstruction
files. Each cycle archives the exact U/V GRIB fields in the run's private
`forcing-input/` artifacts. Decode each JSON artifact's `grib2` field from base64
and compare its SHA-256 with the recorded value to recover the two original GRIB
messages. PostgreSQL and MLflow retain these inputs with the cycle. The workflow exports forecast leads 24 through 48
hours at three-hour intervals and saves the `marola-global-wave` artifact.

Set `MAROLA_WAVE_SUPABASE=true` in Actions and install the writer
credential before dispatch. The workflow checks both before allocating the GPU
runner and imports the completed forecast into Supabase. The artifact remains
available for retrying an interrupted import.

### Set up the Supabase archive

Use a private schema that is outside the Supabase Data API's exposed schemas.
Connect with an administrator and create the schema and two database login
roles. Set separate passwords through `psql` with `\password`.

```sql
CREATE SCHEMA marola_wave;
REVOKE ALL ON SCHEMA marola_wave FROM PUBLIC;
CREATE ROLE marola_wave_writer LOGIN;
CREATE ROLE marola_wave_reader LOGIN;
ALTER ROLE marola_wave_writer SET search_path TO marola_wave, pg_catalog;
ALTER ROLE marola_wave_reader SET search_path TO marola_wave, pg_catalog;
```

In the same admin `psql` connection, use `\password marola_wave_writer` and
`\password marola_wave_reader`. Initialize the schema with the packaged tool
and an administrator service definition, using a direct TLS connection.

```sh
PGOPTIONS='-c search_path=marola_wave,pg_catalog' marola-tools wave-init 'service=marola-wave-admin'
```

Grant the writer the reads needed to verify immutable imports and the inserts
needed to archive a new cycle. The publisher only needs reads.

```sql
GRANT USAGE ON SCHEMA marola_wave TO marola_wave_writer, marola_wave_reader;
GRANT SELECT, INSERT ON marola_wave.marola_wave_cycles, marola_wave.marola_wave_artifacts TO marola_wave_writer;
GRANT SELECT ON marola_wave.marola_wave_cycles, marola_wave.marola_wave_artifacts TO marola_wave_reader;
```

Configure two libpq service files with a `[marola-wave]` entry. Use the
connection values from Supabase **Connect**. With the session pooler on port
5432, append the project ref to the role in the user field.

```ini
[marola-wave]
host=POOLER_HOST
port=5432
dbname=postgres
user=marola_wave_writer.PROJECT_REF
password=WRITER_PASSWORD
sslmode=verify-full
sslrootcert=system
connect_timeout=10
```

Use the writer file as the Actions secret `MAROLA_WAVE_PGSERVICE`. Install the
reader file, with the reader's username and password, on piabrota2 at
`/etc/marola/wave-pg-service.conf` with root ownership and mode `0600`. When
both connections work, enable `MAROLA_WAVE_SUPABASE=true`. Do not commit
either service file.

To seed the regional archive, copy the currently served regional feed rooted
at `/var/lib/marola-waves` to a trusted machine. With the writer service file
selected through `PGSERVICEFILE`, import that directory. The same command
can import a downloaded global artifact by passing `global` and its directory.

```sh
marola-tools wave-import-existing 'service=marola-wave' regional /path/to/regional-feed
```

PostgreSQL stores every imported cycle, including its manifest and every plotted
field. Rows are immutable per feed and cycle. The publisher loads each feed's
latest cycle, registers its artifacts in the `marola-wave` MLflow experiment and
atomically updates the served files. Inspect a global MLflow run by its
`<run_init>/ww3-gpu/global-0p25` name.

The `marola_wave_steps` view exposes each archived field as JSONB. For a
structured grid, the zero-based row and column give the cell index
`row * nx + column`. The grid, valid time and cell values are queryable for older
cycles as well as the current one.

```sql
SELECT run_init, field->>'valid_time' AS valid_time, field->'grid' AS grid,
       field->'hs_cm'->0 AS first_cell_height_cm
FROM marola_wave.marola_wave_steps
WHERE feed = 'global'
ORDER BY run_init DESC, path
LIMIT 10;
```

The page draws the fields with `front/src/WaveLayer.elm` and a MapLibre custom layer,
`front/js/wave_particles_ffi.mjs`: the height grid as a grid texture and, on the forecast layers, the
travel as short, curved crests that move perpendicular to their span. The height grid and crests
are clipped to the basemap's ocean mask, which excludes islands and inland water. The grid uses
the map's projection, so the colours stay on their cells through turns and tilts. The wind layer
(`flow_layer_ffi.mjs`) uses fine, tapered streamlines aligned with the wind. Both layers share
advection and stroke batching in `trails_ffi.mjs` and display a still frame for reduced motion. The difference is computed in Elm (`WaveDiff.elm`) and the producer's scorecard is read
from `WaveScores.elm`. None of it names a winner, and the popups say a forecast is not a swimming
advisory. The layer rail names marola's own run "Marola Wave" and wears marola's badge; NOAA GFS-Wave
wears NOAA's own logo, and both keys and popups say what each model is, with the ww3-gpu and NOAA
sources linked.

## The NOAA GFS wind feed

The Wind layer reads `/wind/latest.json` on demand. Each daily refresh uses the NOAA
GFS 00 UTC cycle at 1° global resolution. It includes 24 hourly 10 m wind fields from
06:00 through 05:00 the next morning in São Paulo (forecast leads 9 through 32).
The feed uses the same structured grid convention as the waves. Its `u10_cms` and
`v10_cms` arrays are eastward and northward velocities in centimetres per second.

The piabrota2 timer starts the packaged `marola-wind-refresh` command at 06:00
America/Sao_Paulo. Each refresh creates a fresh run in the `marola-wind` MLflow
experiment, tags the global grid and uploads the exact site payload as `latest.json`. Publication
atomically replaces the served file after MLflow records the artifact. A failed
refresh leaves the previous forecast available. The fixture build serves
`site/fixtures/wind/latest.json` for local map checks.

## Health checks

`site-health.yml` runs `python3 scripts/site_live_check.py` against the live site every six hours
(the boards, and the crawl files: `robots.txt` names a sitemap, every sitemap `<loc>` and `llms.txt`
link answers 200, `security.txt` has not expired),
separate from the box's build on purpose: a red run here means upstream data is missing (a bulletin
gone stale, a provider down), not that the build is broken, so it must never block a deploy.

## i18n bundling

`site/i18n/*.json` (`pt-BR` is the source locale, `en` is translated, `x-pseudo` is generated,
never translated) are checked and bundled into `site/static/i18n.js` by `scripts/i18n_bundle.py`
(MIP-0054 §5.8): every locale has exactly `pt-BR`'s keys with no empty value, every message parses
in the ICU subset `ui.js` implements and names the same arguments as `pt-BR`'s, and every key has a
note in `context.json`. Edit the catalogs, never `i18n.js`; `--check` fails a stale committed
bundle.

## The new site: Elm and Haskell

The map page is Elm in `front/`, bundled by Vite; the static pages and the server are Haskell in
`back/pages` and `back/server`, one cabal project at the root ([ADR 0005](adr/0005-elm-and-haskell.md)).

| Recipe | What it does |
|---|---|
| `just front-test` | elm-test over `front/tests` (`npm ci` first when `front/node_modules` is missing) |
| `just back-test` | `cabal test all`: the pages' and the server's hspec suites |
| `just front-fmt`, `just back-fmt` | elm-format 0.8.8 and ormolu 0.7.7.0 in check mode; `write` as the argument formats |
| `just golden` | Writes `front/tests/golden.json` |
| `just quality` | Runs all three, with the legacy checks |

The golden file is the parity contract with the old page. `scripts/golden.js` runs the pure functions of
`ui.js`, `app.js` and `flow.js` over a table of inputs and writes what they return. The Elm tests
(`GoldenTests.elm`) read the file and must give the same answers. Change the old code or the table,
run `just golden`, commit the new file; `just golden --check` fails a stale one.

Versions are pinned three ways: `front/package-lock.json` (npm: Vite, vite-plugin-elm, elm-test),
`front/elm.json` (the Elm packages) and `cabal.project.freeze` (every Haskell package, with
`index-state`). To change a Haskell bound, edit the `.cabal` file, run `cabal freeze` at the root and
commit the new freeze file. The first build downloads from npm, package.elm-lang.org and Hackage.

`flake.nix` gives the dev shell node, elm, GHC 9.6, cabal-install and SQLite from the flake's
own `nixpkgs`, pinned by the committed `flake.lock`. That elm is 0.19.2 and refuses `front/elm.json`
(0.19.1, the official release CI uses); `just front-test` needs the official 0.19.1 binary on `PATH`. The freeze file names GHC 9.6.6's `base`;
with another GHC 9.6 minor, run `cabal freeze` again.

## News posts

A post is `site/content/news/YYYY-MM-DD-<slug>.pt-BR.md` plus its `.en.md`, in the format
[`site/content/news/README.md`](../site/content/news/README.md) gives, listed in that file's index.
`python3 scripts/news_build.py` writes every post into the marked block of
`site/static/news.html`, newest first; `--check` fails a stale page, a post missing a language and
any Markdown outside the format. Edit the posts, never the block. Each post shows its reading time,
its words over 200 a minute, rounded up; the `news-post` skill has the rule.

## The `MIP:` trailer

A commit touching `site/static/**` carries `MIP: MIP-NNNN` or `MIP: none — <reason>`.
`scripts/mip-trailer-check.sh` enforces it; `just prepush` runs it over the commits about to be
pushed.

### Build and serve the client

```bash
just dist-build             # front_build.sh (Vite) and marola-pages into dist/, with the assets and csp.txt
just dist-build --fixtures  # also writes data/<area>/ boards from site/fixtures/board.json, and tiles/marola.pmtiles, the fixture base map
just server-run             # http://127.0.0.1:8080, with the security headers (see below)
just front-check            # a Node smoke test of the built page in dist
just pages-parity <dir>     # the pages, byte for byte, against another build's dist
```

`scripts/site_build.sh` runs `scripts/front_build.sh` (`npm ci`, then `vite build` into `front/dist`:
the Elm bundle under `assets/` and `front/public/` copied as it is), copies it to `dist/`, runs
`marola-pages site dist`, and adds the catalogs of `site/i18n/`, the images and the board schema. It
writes `csp.txt` with `marola-server csp`. The pages are every static page (about, support, contact,
contact-sent, 404, news, members) and the metadata files (`robots.txt`, `sitemap.xml`, `llms.txt`,
`humans.txt`, `.well-known/security.txt`), in `dist/` and `dist/en/`. Edit the Markdown in
`site/content/pages/` and the posts in `site/content/news/`, and the chrome words in `site/i18n/`,
never the HTML. The members page reads `site/members/MEMBERS.md`, a copy of marola-dev/.github's file.
`site/members.version` has two lines: the commit the copy came from, and `blob <sha>`, the git blob id
of the copy. The build refuses a copy that does not hash to that id, so a build needs no network.
`just members-check` (in `just quality`) and a test in `back/pages` check the same. To move the
pin, copy MEMBERS.md at the new commit over the file and write both lines of `site/members.version`
(`git hash-object site/members/MEMBERS.md` prints the blob id). A member may have a photo at
`site/static/img/members/<given>-<family>.<png|jpg>`, from `profile/avatars/` at the same commit or
added by hand: lowercase ASCII, accents folded, hyphens for spaces (`barbara-almeida.jpg`). The
page shows it instead of the GitHub avatar or initials; `scripts/members_build.py` keeps
it when it syncs the GitHub avatars, and its `--check` accepts it. `MEMBERS_SOURCE=<file>` reads another
file instead. With no `site/members/MEMBERS.md`, the build fetches the commit. `--no-install` reuses
`front/node_modules`. `dist/`, `front/dist/` and `dist-newstyle/` are not in git.

`just front-check` runs the built page in Node with a small DOM and a MapLibre stub. It does not start
a browser, so it does not prove that the real MapLibre draws the map.

### Run and test the server

```bash
just server-run           # http://127.0.0.1:8080 over dist and data/, with every security header
just back-test            # the pages' and the server's tests (the server's pipeline in memory)
just back-build           # build both Haskell packages; `cabal list-bin marola-server` prints the binary
scripts/server_smoke.sh   # start the built server on a free port, check it, stop it
```

The server builds its CSP header from `Marola.Csp`, which also writes `dist/csp.txt`, so the page and
the server cannot drift. `just server-run` keeps the contact database in `.tmp/marola.db`, which git
ignores. The smoke script needs `just dist-build --fixtures` first. How it runs on a host, with the
variables and the nginx and systemd settings, is in [the hosting page](5-hosting.md).

**The base map in a preview.** `just dist-build --fixtures` puts the fixture tiles in `dist/tiles/`: the world
to zoom 1 and the centre of Florianópolis to zoom 11, enough for the tests and for a map that is coarse
everywhere else. For the real map, cut the host's file once and point the server at its folder:

```bash
nix shell nixpkgs#pmtiles nixpkgs#tippecanoe   # the two tools the dev shell lacks
just basemap-extract .tmp/tiles/marola.pmtiles   # 216 MB, about a minute; .tmp/ is git-ignored
MAROLA_TILES=.tmp/tiles just server-run
```

The style and the glyphs are committed under `front/public/map/`. To change a colour or a layer, edit
`scripts/basemap_style.mjs` and run `just basemap-style`; `just basemap-style --check` fails on a stale
`style.json`. It fetches `@protomaps/basemaps` and the glyph repository into `.tmp/basemap-tools/` on its first
run, so it is not part of `just quality`; `scripts/front_check.js` checks the committed style offline (one local
source, local glyphs, no sprite, no host). [4-reference](4-reference.md#base-map-pin) has the pin and the files.

To try the login by hand, start the fake GitHub and the server in dev mode. The fake GitHub signs in a made-up
user (`smoke-sci`); `MAROLA_DEV=1` lets the server take its URL from the environment and drop `Secure` and the
`__Host-` prefix, which plain HTTP cannot carry. Never set `MAROLA_DEV` on a host.

```bash
cabal run -v0 exe:marola-tools -- fake-github fake-secret 9100 &   # prints the port
printf 'fake-secret\n' > .tmp/github-secret
MAROLA_DEV=1 MAROLA_GITHUB_CLIENT_ID=dev MAROLA_GITHUB_CLIENT_SECRET_FILE=.tmp/github-secret \
  MAROLA_GITHUB_BASE=http://127.0.0.1:9100 MAROLA_GITHUB_API_BASE=http://127.0.0.1:9100 just server-run
```

Then open `http://127.0.0.1:8080/submit` and press the login button. `scripts/server_smoke.sh` does the same
flow with `marola-tools smoke-submit`: login through the redirects, a key, the form with its CSRF token,
the study page and its hash, a report, a withdrawal.

