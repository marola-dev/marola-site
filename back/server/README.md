# marola-server

The site's server: warp and wai, SQLite through sqlite-simple. It serves `dist/` and the board data,
sends the security headers and CSP, takes the contact form, the GitHub login and the study API and
pages, and runs the board's commands ([ADR 0005](../../docs/adr/0005-elm-and-haskell.md),
[docs/5-hosting.md](../../docs/5-hosting.md)).

## Build and test

GHC 9.6.6 and cabal 3.12. The cabal project is the repo's root `cabal.project` (this package and
`back/pages`), and the versions are pinned in the root `cabal.project.freeze`. Run these from the root:

```bash
cabal build exe:marola-server
cabal test marola-server
cabal list-bin marola-server        # the path of the executable
```

The smoke test runs the whole site against a built page, with the checks and the fake GitHub of
`marola-tools` (`back/tools`):

```bash
MAROLA_SERVER_BIN="$(cabal list-bin marola-server)" SMOKE_STATIC=<built page> scripts/server_smoke.sh
```

## Run

```bash
marola-server                        # serves on 127.0.0.1:${MAROLA_PORT:-8080}
marola-server inbox [--delete <id>]  # the contact messages
marola-server csp                    # the Content-Security-Policy header, as scripts/site_build.sh writes it to csp.txt
marola-server studies list|hide|unhide …, marola-server reports [close <id> --note …]
MAROLA_DEV=1 marola-server dev-account --login <name> --age-days <n>
```

| Variable | Meaning |
|---|---|
| `MAROLA_PORT` | the loopback port (8080) |
| `MAROLA_STATIC` | the built page (`dist`, written by `scripts/site_build.sh`) |
| `MAROLA_DATA` | the board data, served under `/data/` before the page's own; `/data/areas.json` is the page's own |
| `MAROLA_TILES` | the folder of the base map's `marola.pmtiles`, answered by byte range under `/tiles/` before the page's own `tiles/` |
| `MAROLA_DB` | the SQLite file |
| `MAROLA_STUDIES`, `MAROLA_STUDIES_QUOTA` | where the PDFs go, and their total size |
| `MAROLA_GITHUB_CLIENT_ID`, `MAROLA_GITHUB_CLIENT_SECRET_FILE` | the GitHub OAuth login; without them `/auth/github/login` offers the public-gist challenge, and the callback still answers 503 |
| `MAROLA_DEV` | `1` on a developer's machine only: plain-HTTP cookies, GitHub URLs from `MAROLA_GITHUB_BASE` and `MAROLA_GITHUB_API_BASE`, and `dev-account` |

## Chat

Chat defaults to offline. For a local app listening on port 8787, run the site with
`MAROLA_CHAT_ENABLED=1 MAROLA_CHAT_UPSTREAM=http://127.0.0.1:8787 MAROLA_DEV=1`.
Open the page at `http://localhost:8080`. In production, omit dev mode, use a private
upstream and set `MAROLA_CHAT_TOKEN_FILE` to the protected bearer credential shared with
the app. Restart after rotating it. nginx must preserve the public Host and replace
X-Forwarded-For with the client address.

`GET /api/chat/health` checks the app without setting a cookie. `POST /api/chat` accepts
JSON with a trimmed question of 1–500 characters, `lang` (`pt-BR` or `en`) and optional
`scope` (`ocean` by default, or `repos`). Browsers must send a matching Origin or Referer.
Each accepted question starts or reuses a signed chat session independent of the GitHub
login. The cookie expires after 24 hours. After 30 minutes without a question, the next
question starts a new session with a fresh cookie. The 20-second deadline includes
waiting for the worker and calling the app. SQLite holds the question and response, including refusals and failed attempts.
Only the identifiers, status and latency go to the chat log.

Keep the database and its adjacent monthly salt outside the served directories. Exclude
the salt from backups. Schedule `marola-server chat-prune --days 90` daily with the same
`MAROLA_DB` as the service. It removes expired turns, inactive sessions and expired
blocks, retaining only aggregate status counts for deleted turns.

## Behaviour worth knowing

- `/tiles/<name>.pmtiles` is the one path that answers a `Range` (one range, 206 or 416), and it
  has a rate-limit window of its own (`Marola.Server.Tiles`).
- A rate-limit window starts at a client's first request, not on a timer.
- A log line is one JSON object: method, path, status, time. The server writes no startup line.
- Warp strips the body of a HEAD response, and the request time is measured until the response is
  ready, not until it is sent.
- A repeated query key takes its first value. The multipart reader and the route matcher are
  written for this server and tested on the requests `cabal test marola-server` and
  `scripts/server_smoke.sh` send.
