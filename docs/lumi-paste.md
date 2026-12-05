# lumi-paste — the authenticated paste drop behind lumi.bountystash.com

A paste service for moving a slab of text between fleet machines and agent
sessions that share no filesystem — from networks where the tailnet is
unavailable but the public edge is not. One table, one python-stdlib process,
one SQLite file; on a 960 MiB host a framework would be memory the user never
reads.

| Layer | Home |
| :--- | :--- |
| the contract (OpenAPI 3.1, the primary artifact) | `modules/user/lumi-paste/openapi.yaml` |
| the server (stdlib python, ~130 lines) | `modules/user/lumi-paste/server.py` |
| user systemd unit, sops secret, traefik route | `hosts/lumi.nix` |
| bearer credential (never in the repo, never in a URL) | sops key `lumi-paste-token` in `modules/secrets.yaml` |
| the data | `~/.local/state/lumi-paste/pastes.sqlite` on lumi |

The contract is served verbatim at `/v1/openapi.yaml`. Paths are versioned
(`/v1/pastes`), auth is an `Authorization: Bearer` header, and the 4xx
semantics are part of the contract: 400 malformed JSON, 401 missing or wrong
bearer, 404 unknown id, 405 wrong method, 413 over the size cap. `/healthz`
is unauthenticated.

## Runtime shape

cloudflared → traefik (`127.0.0.1:8080`) → the `lumi-paste` router matches
`Host + PathPrefix /v1` on `lumi.bountystash.com` and forwards to the service
on `127.0.0.1:8082`. Every other path still lands on the static page, so the two
share one hostname. The unit is a user service with `MemoryMax=48M`; state is
a plain file in the home directory, so nothing in the runtime path is tmpfs.

## Rebuild and restart survival — measured 2026-12-05

Two events, because they are different tests:

**Re-running the generation's `activate`** (what a rebuild executes) leaves the
unit untouched when the unit file is unchanged — same PID before and after,
service active, row intact. lumi cannot rebuild locally (`max-jobs = 0`), but
an unchanged tree produces an identical generation, so activation is the only
event that can disturb the service.

**A full `systemctl --user restart lumi-paste`** (new PID) preserves every
row — the pre-restart paste `7zdytqbt` read back 200 both from loopback and
through the public edge after the restart. The SQLite file is the state; the
process is disposable.

## Re-proving the edge

```bash
TOKEN=$(cat ~/.config/sops-nix/secrets/lumi-paste-token)
# 1. unauthenticated — expect 401 {"error": "missing or wrong bearer token"}
curl -s https://lumi.bountystash.com/v1/pastes/anything
# 2. authenticated create — expect 201 with an id
curl -s -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"title":"t","content":"c"}' https://lumi.bountystash.com/v1/pastes
# 3. read-back — expect 200 with the content round-tripped
curl -s -H "Authorization: Bearer $TOKEN" https://lumi.bountystash.com/v1/pastes/<id>
# the static page must still answer 200 on /
curl -s -o /dev/null -w '%{http_code}' https://lumi.bountystash.com/
```

## The bug the edge caught

The first version never consumed the request body on the 401 path. traefik
pools upstream connections, so the unread bytes poisoned the *next* request on
the reused connection as a phantom 400 — a bug that cannot exist without a
real proxy in front. The fix: consume the body before any rejection; on 413
the connection is closed instead, since the body is intentionally unread. This
is why the proof above runs through the public hostname and never only against
loopback.
