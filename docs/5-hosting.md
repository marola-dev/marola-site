# Hosting

The Haskell server (`back/server`, [ADR 0005](adr/0005-elm-and-haskell.md)) runs on piabrota2 (KVM 4)
behind nginx at `marola.piabrota.art`. It listens on `127.0.0.1` only. nginx ends TLS and sends
the requests on.

## Run it

```bash
just dist-build --fixtures     # the page into dist (a deploy has its own data folder)
just server-run                # development: http://127.0.0.1:8080
cabal list-bin marola-server   # the built binary, after `just back-build`
marola-server                  # what a host runs
marola-server inbox            # the contact messages
```

A path that is not a file and starts with `/docs` gets a 301 to the same path on `https://docs.marola.dev/`
(the legacy 404 page did it with a script, which the CSP forbids; `Marola.Server.Files.docsRedirect`).

The binary links the system SQLite (direct-sqlite with `+systemlib`) and the system brotli, so the host needs
`libsqlite3` and `libbrotli`; building it with cabal also needs `pkg-config`, the `-dev` packages of both and
`zlib` (`ci.yml` installs them); the Nix package carries them in its closure.

## Build with Nix

`nix/package.nix` builds the whole site as one package: the server, the static pages and the Elm page.
The build has no network. The Haskell packages come from nixpkgs' Hackage set
(`haskell.packages.ghc96`, built with `callCabal2nix`), the npm packages from `front/package-lock.json`
(`fetchNpmDeps`, a fixed hash), the Elm packages from `nix/elm-srcs.nix` and `nix/registry.dat`
(`elmPackages.fetchElmDeps`), and MEMBERS.md from `site/members/` (pinned by blob id, see
[the development guide](3-development.md)). `flake.nix` exposes it as `packages.default` and as
`checks.package`.

```bash
just nix-build        # nix build .#default: result/bin/marola-server, result/share/marola/dist
just package-smoke    # starts result/bin/marola-server on a free port, checks / /about.html /en/studies /api/v1/skill.md
```

**State of the build.** On 2026-11-12 `nix build` built it with nixpkgs `177d0540942f` (the rev `flake.lock`
pins) and `scripts/package_smoke.sh` passed on the result: `/`, `/about.html`, `/en/studies` and
`/api/v1/skill.md` answered 200 with the CSP header. Three things in `nix/package.nix` are there for a reason:

- `front/elm.json` names Elm 0.19.1, the official release that `ci.yml` uses and the last one there is. nixpkgs
  ships only a 0.19.2 build of an unreleased commit, which refuses that `elm.json`, so `postPatch` renames the
  version in the build's copy.
- `elm make` verifies `test-dependencies` as well. `postPatch` also empties them in that copy
  (the build never compiles `front/tests/`), so `nix/elm-srcs.nix` lists only the application's packages.
- `nix/registry.dat` is what `elm2nix snapshot` writes in `front/`; `nix/elm-srcs.nix` has the hashes of
  each package's GitHub archive.

After a change to `front/package-lock.json` the `npmDeps` hash is stale: the next `nix build` fails and prints
the one to copy in. The Haskell packages come from nixpkgs' Hackage set with two overrides (`direct-sqlite`
with the system SQLite, `http-types` 0.12.6); a nixpkgs update may need others, and the failure names the package.

The package holds:

- `bin/marola-server`: the server, a native executable (`justStaticExecutables`: Haskell libraries
  linked in, SQLite and the C libraries dynamic). It sets no secret and no `MAROLA_*` variable. The same
  binary runs the commands (`inbox`, `studies`, `reports`, `csp`).
- `share/marola/dist`: the static site, the same tree as `just dist-build` writes into `dist`.
  `MAROLA_STATIC` points here.

There is no `data-seed`. `MAROLA_DATA` is the board data folder, `<area>/latest.json` and the boards, which the board
pipeline writes; the server reads `/data/<x>` there first and then under `dist/data` (`trails/`, which the package
already holds). The one exception is `/data/areas.json`, the picker's list: it is always the build's, because the
board pipeline writes a copy of its own from the areas file of the commit it runs, and an older board folder must not
hide an area the deployed site ships. An empty or missing `MAROLA_DATA` is valid: the boards answer 404 until the
pipeline writes them.

The package does not hold the base map's tiles either. `MAROLA_TILES` is their folder, and the file must be there
before this version runs ([The base map](#the-base-map)).

**What piabrota/nix-os needs.**

1. An input for the source. With `flake = false` it takes no second lockfile (the devkit input of `flake.nix`
   stays out): `marola-site = { url = "github:marola-dev/marola-site/<commit>"; flake = false; };`. Then
   `pkgs.callPackage "${inputs.marola-site}/nix/package.nix" { }` gives the package, built with the nix-os nixpkgs.
   That nixpkgs must have `haskell.packages.ghc96`, `elmPackages.elm` and `fetchElmDeps`, `fetchNpmDeps`,
   `npmHooks` and `nodejs`.
2. The unit, with these variables: `MAROLA_PORT`, `MAROLA_STATIC=<package>/share/marola/dist`, `MAROLA_DATA`,
   `MAROLA_DB`, `MAROLA_STUDIES`, `MAROLA_TILES`, `MAROLA_GITHUB_CLIENT_ID` (see [Variables](#variables)). Never set `MAROLA_DEV`.
3. A state directory (`StateDirectory=marola`) for the database, `csrf.key` and the studies. The package is
   read-only in the store; only the state directory is writable.
4. A secret file for the GitHub client secret, passed with `LoadCredential=` and named by
   `MAROLA_GITHUB_CLIENT_SECRET_FILE=%d/github-client-secret` ([The GitHub login](#the-github-login)). The secret
   stays out of the Nix store and out of the environment.
5. nginx that **replaces** `X-Forwarded-For` (`$remote_addr`, not `$proxy_add_x_forwarded_for`) and sends
   `Host $host` ([nginx](#nginx)).
6. `MemoryMax=256M`. The server's resident set was 20 MB after the start (`scripts/server_smoke.sh`,
   2026-11-12). Nobody measured it under load or during a 20 MB upload; read `MemoryPeak` after the first weeks.
7. A backup of `marola.db`, `csrf.key` and `MAROLA_STUDIES` together ([The studies and their backup](#the-studies-and-their-backup)).
8. `marola.pmtiles` in `MAROLA_TILES`, readable by the unit, before the first start of a version with the
   self-hosted base map ([The base map](#the-base-map)). It needs no backup: the script cuts it again.

## Variables

| Variable | Default | What |
|---|---|---|
| `MAROLA_PORT` | `8080` | The port on `127.0.0.1`. The server never listens on another address. |
| `MAROLA_STATIC` | `dist` | The built page. Served at `/`. Read-only. |
| `MAROLA_DATA` | `data` | The board data. `/data/<x>` is read here first, then under `MAROLA_STATIC`, except `/data/areas.json` (the picker's list, always the build's). Read-only. |
| `MAROLA_DB` | `data/marola.db` | The SQLite file: the contact messages, and the accounts, API keys, studies and reports of [ADR 0004](adr/0004-study-submission.md). The server creates it and its folder at start, and moves its tables to the current version (`PRAGMA user_version`). |
| `MAROLA_STUDIES` | `data/studies` | The PDFs of the studies, as `<sha256>.pdf`, mode 0640, in a folder of mode 0750 with a `.incoming` folder for uploads in progress. Outside `MAROLA_STATIC` and never served as a file tree. |
| `MAROLA_TILES` | `data/tiles` | The folder of the base map's file, `marola.pmtiles`. `/tiles/<name>.pmtiles` is read here first, then under `MAROLA_STATIC/tiles` (the fixture of an offline build). Read-only. Without the file the map page shows its list and the note "the map did not load". |
| `MAROLA_STUDIES_QUOTA` | `2147483648` (2 GiB) | The most bytes the stored PDFs may take. Past it, a new file gets 507. A wrong number stops the start with exit code 2. |
| `MAROLA_GITHUB_CLIENT_ID` | unset | The client id of the GitHub OAuth app. Public. |
| `MAROLA_GITHUB_CLIENT_SECRET_FILE` | unset | A path to the file that holds the client secret. The secret is read from that file at each login, never from an environment variable, and never logged. Without the id and the file, `/auth/github/login` offers the public-gist challenge instead, and the rest of the site works. |
| `MAROLA_DEV` | unset | Only the value `1` enables it: the command `dev-account`, cookies without `Secure` and the `__Host-` prefix (plain HTTP), and `MAROLA_GITHUB_BASE` and `MAROLA_GITHUB_API_BASE` (a fake GitHub for tests). Never set it in the unit. |
| `MAROLA_EMBED_FROM` | unset | The origins whose pages may frame `/embed`, separated by spaces or newlines (`https://cantodasaguas.org`), and no other page is frameable ([Embedding the map](4-reference.md#embedding-the-map)). A literal `\n` from a systemd `Environment=` value counts as a separator too. Unset or empty is `frame-ancestors 'none'`: the embed is refused closed. A file the box owns, like its other secrets; never a wildcard. The first entry is Canto das Águas. |

A relative path counts from the working directory of the process. Use absolute paths on a host.
A wrong `MAROLA_PORT` or `MAROLA_STUDIES_QUOTA` stops the start with exit code 2.

## What the server does

- Answers `GET /tiles/<name>.pmtiles` from `MAROLA_TILES` with byte ranges ([The base map](#the-base-map)); the
  name is 1 to 64 of `a-z`, `0-9` and `-`, and anything else under `/tiles/` gets 404. No other file answers a range.
- Serves files from the two roots only. A hidden file, a folder, a `..`, a backslash, an encoded
  slash, a NUL byte or an empty segment (`//`) gets 404. `/contact` finds `contact.html` when the
  page has one.
- Sends the security headers ([ADR 0005](adr/0005-elm-and-haskell.md) keeps them) on every response that
  reaches the middleware, an error or a 429 included.
- Answers an exception with a plain 500 page.
- Refuses a body over 1 MB (413), except on `POST /api/v1/studies`, whose limit is 21 MB, and a client over its rate limit (429, with `Retry-After`): 300
  requests a minute, and 10 POST requests in 10 minutes.
- Sends a path that matches no file the 404 page (`404.html`, or `en/404.html` below `/en/`) with status 404.
- Takes `POST /contact` and `POST /en/contact` (`email`, `message`, honeypot `website`) and stores it in SQLite.
  It answers 303 to `/contact-sent.html`, or `/en/contact-sent.html` for the English route.
- Logs one JSON line for each request (method, path, status, time). No address, no query, no body.
- Takes the study API of [ADR 0004](adr/0004-study-submission.md): `POST /api/v1/studies` (an API key, `?dry_run=1`),
  `GET /api/v1/studies`, `GET /api/v1/studies/<id>`, `GET /api/v1/skill.md` and `GET /studies/<id>.pdf`. The upload
  is streamed to `MAROLA_STUDIES/.incoming`, hashed, checked and moved to `<sha256>.pdf`. It logs the study id and the
  account id, and never the title, the text, the file name or an address.

## NOAA GFS-Wave

The standalone NOAA map layer reads `/waves/noaa/latest.json`. On piabrota2, the
`marola-noaa-wave-refresh.timer` starts at 02:00, 08:00, 14:00 and 20:00 in
São Paulo (05, 11, 17 and 23 UTC), five hours after each NOAA model
initialization. It runs `marola-noaa-wave-refresh --output /var/lib/marola-noaa-wave`
from the installed package. The command downloads NOAA `gsouth.0p25` fields in
three-hour steps from model initialization through +168 h and samples them
onto the regional 0.1° grid.

The service publishes a complete cycle by replacing `latest.json` atomically.
Failed fetches leave the earlier cycle available and systemd retries. Nginx
serves the generated files directly. Each refresh runs without a GitHub
workflow, site build, deployment or approval. The difference and scorecard
continue to read the paired comparison feed at `/waves/latest.json`.

## The studies and their backup

Size the disk for `MAROLA_STUDIES_QUOTA` (2 GiB by default) plus the database. A study is a row in `marola.db`
and a file in `MAROLA_STUDIES`; back both up together, or a row can name a file that the copy lacks. Take the
database copy first and the folder second: a file without a row is harmless, a row without a file is not.

```bash
sqlite3 /var/lib/marola/marola.db ".backup '/var/backups/marola/marola-$(date +%F).db'"
rsync -a /var/lib/marola/studies/ /var/backups/marola/studies/
```

Files are named by their SHA-256, so `rsync` copies each one once. Delete nothing under `.incoming` while the
server runs; a file there older than a day is a failed upload and is safe to remove. A study that the board hides
keeps its file on disk (the tombstone keeps the hash). The board deletes a file with `studies hide <id> --purge`
([the board runbook](6-board.md)), never by hand.

**A restore of a backup undoes a purge.** A backup taken before the purge still holds
the file and the old database row. After a restore, the file is back on disk and the row no longer says it was
purged, so a hidden study stays unserved but the file exists again. The board records every purge (the line that
the command prints: date, id, hash). After any restore, read that record and purge those studies again. Keep
backups only as long as you need them: a deleted file lives in every backup that is older than its purge.

## The base map

The map page draws the site's own tiles ([ADR 0006](adr/0006-self-hosted-basemap.md)): one PMTiles file,
`marola.pmtiles`, which the browser reads a few kilobytes at a time with HTTP `Range` requests to
`/tiles/marola.pmtiles`. The style and the glyphs are in the package (`dist/map/`); the tiles file is host data,
like the boards. It is 216 MB (215,993,204 bytes for the build of 2026-11-12) and it is never in git or in the Nix
package.

**Put the file on the host before you deploy this version.** A page of this version with no tiles file starts no
map: it shows the beach list and the note. The order is: cut the file, copy it, check it, then switch the package.

```bash
# on any machine with network (about 220 MB of download from build.protomaps.com, a minute or two)
nix shell nixpkgs#pmtiles nixpkgs#tippecanoe nixpkgs#nodejs nixpkgs#curl
scripts/basemap_extract.sh /tmp/marola.pmtiles     # prints the size and the sha256
# to the host: write beside the live file, then rename, so a reader never sees half a file
scp /tmp/marola.pmtiles piabrota2:/var/lib/marola/tiles/marola.pmtiles.new
ssh piabrota2 'chmod 0644 /var/lib/marola/tiles/marola.pmtiles.new && mv /var/lib/marola/tiles/marola.pmtiles.new /var/lib/marola/tiles/marola.pmtiles'
# after the deploy
curl -s -o /dev/null -w '%{http_code} %{size_download}\n' -H 'Range: bytes=0-16383' https://marola.piabrota.art/tiles/marola.pmtiles   # 206 16384
```

`scripts/basemap_extract.sh` reads the pin in `site/basemap.version` (a Protomaps daily build and its b3sum) and
the areas in `site/areas.json`, and writes a sparse pyramid: the world to zoom 6, Brazil to zoom 9, and zoom 10 to
15 in a box around each area (its `radius_km` plus 50 km). Outside a box the page draws the coarser tile it has,
so the map gets vague, never empty. `--dry-run` prints the plan with no network.

**To update it** (new OpenStreetMap data, or a new area in `site/areas.json`): Protomaps keeps a daily build for
about a week (its list held the last seven on 2026-11-12), so move `site/basemap.version` to a build that
[builds.json](https://build-metadata.protomaps.dev/builds.json) lists today (its `key` and `b3sum`), run the script,
and replace the file with the same rename. The server needs no restart: the file's ETag is its size and
modification time, the browser's PMTiles reader sees it change and reads the new file, and a cached range lives a
day at most (`Cache-Control: public, max-age=86400`). A new area needs its tiles on the host before the page that
lists it.

**Who serves it.** Two ways, and the first is the default:

1. **The server** (recommended to start with): `GET /tiles/marola.pmtiles` goes through the `location /` below like
   every other request. It answers one range per request with 206, `Content-Range` and `Accept-Ranges`, a bad range
   with 416, and sends the security headers. No nginx change, the same on every host, and tested
   (`TileSpec`, `scripts/server_smoke.sh`). The tiles have their own rate limit (6000 requests a minute per client),
   apart from the page's 300.
2. **nginx**, when the tiles become most of the traffic: nginx sends the file with `sendfile` and the request never
   reaches the server. It must repeat the headers the server would send, and the unit's files must be readable by
   nginx:

   ```nginx
   location = /tiles/marola.pmtiles {
       alias /var/lib/marola/tiles/marola.pmtiles;
       types { }
       default_type application/octet-stream;
       gzip off;
       add_header Cache-Control "public, max-age=86400" always;
       add_header Strict-Transport-Security "max-age=63072000; includeSubDomains" always;
       add_header X-Content-Type-Options "nosniff" always;
       add_header Cross-Origin-Resource-Policy "same-origin" always;
   }
   ```

   With `DynamicUser=yes` the state folder is private to the unit, so for this way the file lives outside it
   (`/srv/marola/tiles/`, say) and `MAROLA_TILES` is not needed. Nobody has run this configuration yet.

Do not put a cache or a CDN that drops `Range` or rewrites `ETag` in front of the file: the reader would get the
whole file for every tile.

## nginx

nginx must send the real client address in `X-Forwarded-For`, and it must **replace** the header,
not append to it. The server counts that header only when the peer is `127.0.0.1`, and it uses the
last entry. nginx must also send the public host in `Host`: the contact form checks `Origin` against
it, and a wrong `Host` makes every post fail with 403.

```nginx
server {
    listen 80;
    server_name marola.piabrota.art;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    http2 on;
    server_name marola.piabrota.art;

    # ssl_certificate and ssl_certificate_key: the host's own (ACME).

    # HSTS once: nginx sends it, and hides the copy of the server. nginx's own error pages get it too.
    proxy_hide_header Strict-Transport-Security;
    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains" always;

    # The server refuses more than 1 MB itself. The study upload has its own location below, with
    # a larger limit; do not raise this one.
    client_max_body_size 1m;

    # The study upload, by the API and by the web form: 21 MB (a 20 MB file and the form fields). The server streams the file to its
    # own folder, so nginx passes it through and does not buffer it to disk first.
    location ~ ^(/en)?/submit$|^/api/v1/studies$ {
        client_max_body_size 21m;
        proxy_request_buffering off;
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Without `X-Forwarded-For`, every visitor shares the rate-limit window of `127.0.0.1`.

## The GitHub login

The study form and the account page need a login with GitHub (the web flow, empty scope: the server reads only
the public profile: id, login and the date the account was made). The owner registers the OAuth app on GitHub;
an agent cannot do it.

1. In GitHub, Settings, Developer settings, OAuth Apps, make an app. Its callback URL is
   `https://marola.dev/auth/github/callback`. Ask for no scope.
2. Put the client id in `MAROLA_GITHUB_CLIENT_ID`.
3. Write the client secret to a file only root can read, for example `/etc/marola/github-client-secret` (mode 0600).
   The unit passes it with `LoadCredential=`; systemd puts a copy in `$CREDENTIALS_DIRECTORY`, which `%d` names in
   `MAROLA_GITHUB_CLIENT_SECRET_FILE`. The secret is never in an environment variable, a log or the repository.
4. Restart the unit. `/auth/github/login` redirects to GitHub, and the callback starts a session of 12 hours.

The cookies are `__Host-msess` and `__Host-mstate`, so the site must be served over HTTPS (nginx sends
`X-Forwarded-Proto`; the server always sets `Secure`). The server makes `csrf.key` next to `MAROLA_DB` at the first
start (mode 0600); back it up with the database, because a restart without it only invalidates open forms.
The upload location of nginx above covers `/submit` and `/en/submit`.

**Without the OAuth app**, `/auth/github/login` does not answer 503: it offers a public-gist challenge. The visitor
names their GitHub account, the server prints a one-time file name (`marola-<nonce>.txt`), and the visitor creates a
public gist with that name. The server checks the gist and the account's creation date against the unauthenticated
GitHub API, then starts the same 12-hour session. The challenge is signed in the `__Host-mlogin` cookie and lasts
10 minutes; no password, token or secret reaches the server. The unauthenticated GitHub API allows 60 requests an
hour per address, and one login uses two, so the fallback is for the first weeks and a small site. Configure the
OAuth app when `github.clientId` can be set on the box; the page then uses the OAuth flow without a change here.

## systemd

Recommended settings for the unit. The server needs no write access except to its state folder.

```ini
[Service]
ExecStart=/opt/marola/server/bin/marola-server
Environment=MAROLA_PORT=8080
Environment=MAROLA_STATIC=/opt/marola/dist
Environment=MAROLA_DATA=/opt/marola/data
Environment=MAROLA_DB=/var/lib/marola/marola.db
Environment=MAROLA_STUDIES=/var/lib/marola/studies
Environment=MAROLA_STUDIES_QUOTA=2147483648
Environment=MAROLA_TILES=/var/lib/marola/tiles
Environment=MAROLA_GITHUB_CLIENT_ID=<the public client id>
Environment=MAROLA_GITHUB_CLIENT_SECRET_FILE=%d/github-client-secret
LoadCredential=github-client-secret:/etc/marola/github-client-secret
DynamicUser=yes
StateDirectory=marola
MemoryMax=256M
ProtectSystem=strict
ProtectHome=yes
NoNewPrivileges=yes
PrivateTmp=yes
Restart=on-failure
```

`ProtectSystem=strict` makes the whole file system read-only for the server except
`StateDirectory`, so the page and the data are read-only by construction. The deploy writes
`/opt/marola/dist` and `/opt/marola/data` as another user. The target of `MemoryMax=256M` comes
from a measured start at 20 MB resident (`scripts/server_smoke.sh` fails above 100 MB). Nobody
measured the server under load yet; watch `MemoryPeak` after the first weeks.

A dry run and a real upload both write the upload to a file while it is read (decision 20 of [ADR 0004](adr/0004-study-submission.md)): the real one under
`MAROLA_STUDIES/.incoming`, the dry run in the unit's private `/tmp` (`PrivateTmp=yes`), deleted when the request ends. On a
host where `/tmp` is a memory file system, a 20 MB dry run counts against `MemoryMax` while it runs.

## The messages and their backup

Read the messages as root, with the unit's variables:

```bash
sudo env MAROLA_DB=/var/lib/marola/marola.db /opt/marola/server/bin/marola-server inbox
sudo env MAROLA_DB=/var/lib/marola/marola.db /opt/marola/server/bin/marola-server inbox --delete 12
```

Each message is personal data (an email and a text). Delete a message when the reply is sent and
nobody needs it.

Back up `marola.db` with SQLite's own copy, which is safe while the server runs:

```bash
sqlite3 /var/lib/marola/marola.db ".backup '/var/backups/marola/marola-$(date +%F).db'"
```

The database uses the default rollback journal, so no `-wal` file exists. Keep the backups as
private as the file itself.

## Rollback

Publish each build into its own folder (`/opt/marola/server-<commit>`) and point
`/opt/marola/server` at it with a symbolic link. To go back, point the link at the earlier folder
and restart the unit. The tables only grow: an older server ignores the study tables, and a newer one moves
the database to its version at start (`PRAGMA user_version`; see [ADR 0004](adr/0004-study-submission.md)). Do not
delete `MAROLA_STUDIES` on a rollback: the rows name those files. The page (`dist`) rolls back the same way.

## What the server does not cover

The measured state of the server's checks, the owner steps for `.github/` and the repository settings, and the
vulnerability report of the packages are in [7-quality](7-quality.md). The API is described at
`/api/v1/openapi.json` (`back/server/src/Marola/Server/OpenApi.hs`); the reporting policy is [SECURITY.md](../SECURITY.md).

- A response that Warp writes before the application runs (a malformed request line) has no security
  headers. HSTS comes from nginx for these.
- The rate limit is in memory and resets on a restart.
- Each tile is a request and a line in the log: a visitor who drags the map writes some hundreds of lines. Nobody
  has measured the log's growth on the host; serving the file from nginx ([The base map](#the-base-map)) ends it.
- A `Range` with a list of ranges gets 416, not a multipart answer. The PMTiles reader never sends one.
- There is no limit on the size of the message table. Look at `inbox` from time to time.
- The rate limit of a key is in memory too. The limits of an account (one study in 10 minutes, 10 in a day) are
  counted from the studies table and survive a restart.
- The quota counts the files in `MAROLA_STUDIES`. The disk under it needs the quota plus the space of a running upload (21 MB).
