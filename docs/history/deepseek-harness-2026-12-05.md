# DeepSeek Harness on delphi — retired runtime narrative

Moved verbatim from `docs/delphi-runtime.md` on 2026-12-05, when the harness was retired: `dsh-web` and `tailscale-serve-dsh` no longer exist as units, the module import lives in `hosts/delphi/dsh-web.shadow.nix`, and there is no 8443 mount. Kept because the login-door analysis, the OAuth loopback constraint and the asymmetry measurements stay true if the harness is revived.

## DeepSeek Harness (tailnet only)

The harness runs **here** so a thin client can use this host's CPU, disk and
workspaces from its own browser. It is published on the **tailnet only**:
`tailscale serve` terminates TLS at the MagicDNS name and proxies to the loopback
app, so the public vhost carries the landing page and `/healthz` and nothing else.

- `services.dshWeb` — loopback `:3080`, `--public-url
  https://delphi.cloudforest-kardashev.ts.net:8443/`, `--trusted-host` the same
  `host:port`. Mounted at the root, so there is no prefix to strip.
- `tailscale-serve-dsh.service` — `tailscale serve --bg --https=8443
  http://127.0.0.1:3080`. tailscaled issues and renews the certificate (no ACME,
  no cert file to own); 8443 because nginx owns `0.0.0.0:443`.
- `Host` survives the front (measured: `Host: delphi.cloudforest-kardashev.ts.net:8443`
  reached the upstream verbatim). Two things depend on it: dsh fences `/api` on the
  authority, and the session cookie is keyed to it.

Verify from a *client*, not from the host:

```bash
getent hosts delphi.cloudforest-kardashev.ts.net    # must resolve (see below)
dsh-remote --status                                 # service + ingress + real probe
curl -s -o /dev/null -w 'public=%{http_code}\n' https://delphi.bountystash.com/deepseek/   # 404
```

**An unsigned worker has exactly two ways in.** Upstream
accepts the DeepSeek OAuth callback only on a loopback origin with an explicit
port (`dsh-deepseek-account-platform` `loginOrigin()`, whose own comment reads
"remote domains and path-based proxies are unsupported"; the UI passes
`window.location.origin`). So the in-page Sign-in button cannot complete through
`/deepseek/` — it fails with a protocol error, not a network one. The launcher
covers both working doors:

```bash
dsh-remote --login       # temporary 127.0.0.1:<port> forward; sign in there, and
                         # the forward closes itself when the credential lands
dsh-remote --sync-auth   # import a signed-in client's ~/.dsh credential over ssh
```

The harness needs no account to *boot*: measured with the credential moved aside,
`dsh-web` stayed active, published its URL and served the page (`200`), and
`--status` reported `account NONE` instead of looking broken.

**It needs a model key as well as the account grant.** A signed-in worker whose
env lacks `DEEPSEEK_API_KEY` fails every turn with `MISSING_CREDENTIAL … no API
key for provider route "deepseek-official"` — the account is fine, the model is
not. `services.dshWeb` renders the key from sops into the unit's
`EnvironmentFile` (`/run/secrets/rendered/dsh-web.env`); a login shell does **not**
inherit it, so reproduce a turn with the unit's env and never with `dsh` alone:

```bash
ssh delphi 'set -a; . /run/secrets/rendered/dsh-web.env; set +a; dsh --profile headless "reply OK"'
ssh delphi 'tr "\0" "\n" < /proc/$(systemctl show -p MainPID --value dsh-web)/environ | grep -c "^DEEPSEEK_API_KEY=sk-"'
```

**Operating it.** It is a systemd unit, not a tmux window — Ctrl+C in a shell
does nothing to it, and an open tab outlives any restart:

```bash
ssh delphi sudo systemctl stop dsh-web       # app down; nginx keeps :443, so /deepseek/ 502s
ssh delphi sudo systemctl disable dsh-web    # stays down across boots (it ships enabled)
ssh delphi sudo systemctl restart dsh-web    # the EnvironmentFile is read at start
```

Stopping `dsh-web` takes the app down for tailnet clients too, and the front then
answers `502`; `sudo systemctl stop tailscale-serve-dsh` removes the entry point.

**The name does not resolve by default, and that is the one client-side step.**
The fleet resolver pins `~.` to its own DNS, so `*.ts.net` returns nothing
(`getent hosts` on frieren before the 2026-10-21 rebuild: empty). The mapping now
lives in `modules/profiles/base-node.nix` (`networking.hosts`), stated once for
the fleet; `dsh-remote` names a missing entry instead of blaming the worker.

**Why it left the public internet.** The vhost used to publish `/deepseek/`
behind nothing but a bearer token, while the worker runs as `devji`, whose
`~/.ssh/user_ca_key` is the fleet user CA — a leaked URL was fleet SSH authority,
not a chat pane. Measured after the move: public `/deepseek/` **404**, tailnet
page `200` with six sockets to `:3080`. What is still open is the worker's own
shell as `devji`: a dedicated user without a `~/.ssh` is the next step.

**The network is asymmetric and the fleet link is the bottleneck** (measured
2026-10-21): 172 MB/s down (~1.38 Gbps), 54 MB/s up (~430 Mbps), 101 MB/s sync
disk write — but only 50/20 Mbps over WireGuard to frieren. Never point this
host's substituters at the LAN cache: pull from upstream at line rate and push to
Cachix, which is also why `8f7cd042` decoupled it.

`tailscale serve` cannot take 443 on the tailnet address while nginx holds
`0.0.0.0:443` (`bind: address already in use`, 2026-10-21), hence 8443 — a port
visible only inside the tailnet.
