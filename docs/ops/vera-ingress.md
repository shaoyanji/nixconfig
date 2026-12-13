# vera ingress — one outbound tunnel, no open port

Vera (`vera-elven-goddess`, LiveTerminal Ubuntu 24.04, 4 vCPU / 8 GiB / 20 GiB)
is a development sandbox that has no routable address of its own: the provider
translates egress only, so `77.42.58.136:22` times out from outside and
`93.127.139.146:10033` presents lumi's host keys (`inventory.toml`
`[hosts.vera.notes]`). This page is the procedure for the one shape that works
there — a Cloudflare Tunnel the guest dials out through, so the edge forwards
`vera.bountystash.com` back down a connection vera opened.

It is the lumi pattern (`hosts/lumi.nix` header comment) on a host the flake
does not manage. Nothing here is a NixOS module: the unit is installed by hand,
beside the token, outside the closure.

## What the tree carries

| Path | Installed as | Why |
| :--- | :--- | :--- |
| `hosts/vera/cloudflared-vera.service` | `/etc/systemd/system/cloudflared-vera.service` | the unit: user, `EnvironmentFile`, `tunnel run`, restart policy |
| `hosts/vera/cloudflared-vera.service.d/hardening.conf` | `/etc/systemd/system/cloudflared-vera.service.d/hardening.conf` | the drop-in: empty capability set, `ProtectSystem=strict`, `AF_INET/AF_INET6/AF_UNIX` only |
| `hosts/vera/vera-web.service` | `/etc/systemd/system/vera-web.service` | the origin: `busybox httpd` on `127.0.0.1:8080`, `User=nobody`, loopback bind only |
| `hosts/vera/web/index.html` | `/srv/vera-web/index.html` | what the origin serves; a tunnel forwards a whole origin, not a path |

Two facts about this host decide that shape, both measured on 2026-12-09. `/home/dev` is mode `0750`, so a system user cannot execute anything reached through `~/.nix-profile` — a transient unit pointed at the Nix profile binary failed `203/EXEC` under `DynamicUser=yes`. And the drop-in's full property set is compatible with the connector: run as `User=nobody` with `ProtectSystem=strict`, `ProtectHome=yes`, an empty `CapabilityBoundingSet`, `RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX` and `SystemCallFilter=@system-service`, cloudflared registered a QUIC connection to the edge (`location=dme05`, ICMP proxy disabled as expected).

The token is the one thing the tree deliberately does not carry. cloudflared
reads `TUNNEL_TOKEN` from `/etc/cloudflared/vera.env` (owner
`root:cloudflared`, mode `0640`) — environment only, never argv, so it is not in
`systemctl status` output and not in the journal.

## Enrolment (operator, from a host that can decrypt `cfcertpem`)

vera holds no fleet sops key by design, so the tunnel is created where the
`cfcertpem` secret already lands — lumi — and only the token travels.

```bash
# 1. On lumi: create the tunnel and the proxied CNAME (lumi has ~/.cloudflared/cert.pem)
cloudflared tunnel create vera
cloudflared tunnel route dns vera vera.bountystash.com
cloudflared tunnel token vera            # prints the token once; do not paste it into chat

# 2. Create the service account, then carry the token as stdin, never as an argument
cloudflared tunnel token vera |
  ssh dev@vera-elven-goddess.lt.internal 'sudo groupadd --system cloudflared &&
    sudo useradd --system --gid cloudflared --home /var/lib/cloudflared --shell /usr/sbin/nologin cloudflared &&
    sudo install -d -m 0750 -o root -g cloudflared /etc/cloudflared &&
    sudo sh -c "umask 027; { printf %s TUNNEL_TOKEN=; cat; } > /etc/cloudflared/vera.env" &&
    sudo chown root:cloudflared /etc/cloudflared/vera.env &&
    sudo chmod 0640 /etc/cloudflared/vera.env'

# 3. On vera: the binary and the units
sudo install -m 0755 "$(command -v cloudflared)" /usr/local/bin/cloudflared
sudo install -D -m 0644 hosts/vera/cloudflared-vera.service /etc/systemd/system/cloudflared-vera.service
sudo install -D -m 0644 hosts/vera/cloudflared-vera.service.d/hardening.conf \
  /etc/systemd/system/cloudflared-vera.service.d/hardening.conf
sudo systemctl daemon-reload
sudo systemctl enable --now cloudflared-vera.service

# 4. Where the edge should send it (dashboard, or `cloudflared tunnel route` if the
#    ingress is managed in the config instead): vera.bountystash.com → http://127.0.0.1:8080
```

`cloudflared` on vera comes from `nix profile install nixpkgs#cloudflared`
(2026.11.1 at the time of writing); the unit runs `/usr/local/bin/cloudflared`
so a store-path change cannot break a system unit.

## Verification — the two things that can lie

1. **The origin answers locally, and nothing else started listening.** The
   tunnel adds no listener on vera; if a public port appeared, this is not the
   tunnel that did it.

   ```bash
   curl -sI http://127.0.0.1:8080/ | head -1      # the origin itself
   ss -tlnp | grep -v '127.0.0.1\|::1'            # must show only sshd on :22
   ```

2. **The public name resolves to the edge and the edge reaches the origin.**

   ```bash
   curl -sI https://vera.bountystash.com/ | head -3   # cf-ray in the headers = the edge
   journalctl -u cloudflared-vera.service -n 20       # 'Registered tunnel connection'
   ```

A `502` from the edge with the origin answering locally means the ingress rule
points at the wrong port; a `530` means the DNS record is not on the tunnel.

## Boundaries

- **No firewall rule on vera.** The tunnel is outbound; `ufw` stays inactive and
  sshd on `:22` is the only listener `ss` shows. A unit that opens a port here is
  the failure this page exists to prevent.
- **The tailnet is the declared ingress; this tunnel is not.** `main` declares
  `[hosts.vera.network] tailscale = true` and `tailscale_ip = "100.114.16.46"`,
  and fleet reachability is proven there (`ssh dev@100.114.16.46` answers
  `vera-elven-goddess`). A second, tailnet-only surface follows the same rule:
  `vera-gemini` (agate) on `:1965`, installed by `task vera:gemini:up`
  (`scripts/task/vera-gemini.sh`). The tunnel below answers **public ingress
  only** — never fleet reachability — and its absence changes nothing about the
  tailnet path. This page does not flip `tailscale` and does not enrol the
  capsule; both are their own changes with their own proof.
- **No public Funnel.** The tailnet policy does not allow `vera` in the funnel
  node list, and the fleet's doctrine is that the tailnet is the trust boundary
  (`docs/control-plane-architecture.md`).
- **One site per origin port.** `cloudflared` forwards a whole origin. A second
  site on this host needs either its own port or a local reverse proxy in front
  of both — the same rule as `tailscale serve` ("a port is the mount, not a
  path", `docs/delphi-runtime.md`).
- **Not a fleet service.** Nothing here is warmed, deployed or asserted: the
  tunnel is opt-in per host, and `inventory.toml` records it as a `services` row
  with no port, because an outbound tunnel has none to declare.

## Enrolment record (2026-12-12)

PR 42 merged as `bcfa934b`; the tunnel this page describes now exists, and the
origin answers behind it. The steps below are the ones that were actually run,
including the one this page had left as "dashboard or config".

| Step | What happened |
| :--- | :--- |
| `cloudflared tunnel create vera` (lumi) | id `81aa641e-2c6a-4399-86a4-4b4da5f55588`, credentials at `~/.cloudflared/<id>.json`, minted from the `cfcertpem` secret |
| `cloudflared tunnel route dns vera vera.bountystash.com` | proxied CNAME to `<id>.cfargotunnel.com`; the name did not exist before, so nothing was overwritten |
| ingress, via `PUT /accounts/<acct>/cfd_tunnel/<id>/configurations` | `vera.bountystash.com → http://127.0.0.1:8080` plus a `http_status:404` catch-all. **A token-run tunnel is remotely managed** — a local `config.yml` would be ignored, so the rule has to live in the API. cloudflared logged `Updated to new configuration … version=0` on start |
| token, `cloudflared tunnel token vera \| ssh …` | `/etc/cloudflared/vera.env`, `root:cloudflared`, `0640`, 194 bytes; carried as stdin on both hops, never argv |
| origin | `/srv/vera-web/index.html` + `vera-web.service` (`busybox httpd -f -p 127.0.0.1:8080`) |

Verification, all measured on vera unless stated:

1. `journalctl -u cloudflared-vera` — four `Registered tunnel connection`
   events (QUIC, `hel01` and `waw03`), precheck `Environment is healthy`.
2. `curl -sS https://vera.bountystash.com/` from outside — `HTTP/2 200`, body
   `<title>vera</title>`; `/nope` answers `404` from the catch-all rule.
3. `ss -tlnp` on vera still lists only `sshd` on `:22` publicly, plus the
   loopback origin on `127.0.0.1:8080`. `ufw` stays inactive: the tunnel is
   outbound and opens nothing.

One thing this page had wrong in prose: it offered "dashboard, or
`cloudflared tunnel route` if the ingress is managed in the config instead".
For a tunnel created with `cloudflared tunnel create` and run with its token,
there is no local config — the ingress is the remote configuration, and the API
is the reproducible way to set it.

### Triage of PR 42, for the record

**Verdict: land it after one mechanical resolution; do not rewrite the branch.**
PR 42 (`vera: correct the four network notes to the measured tailnet facts`,
head `bf41d5d9`) carries this page, the unit, the drop-in and the inventory row.
It was opened against `a343543a` and `main` has since taken the tailnet
correction itself plus the Gemini capsule, so GitHub reports it `DIRTY` with one
conflicting file and nothing else.

| Fact | Measured |
| :--- | :--- |
| Merge base → head | `a343543a` → `bf41d5d9`, 4 files, +205/−2 |
| `main` at triage | `7a8e39ae` (18 commits past the base, incl. #44 `vera-gemini` :1965) |
| Merge result | one conflict: `inventory.toml`, `[hosts.vera.software]` — both sides added a `services` row and rewrote `key_services` |
| Everything else | auto-merges: `hosts/vera/**` and this page are new files on both sides of the base |
| Files on `main` | `hosts/vera/` still absent on `main`, so the unit and drop-in are novel to this PR |

The conflict is a union, not a decision: keep `main`'s `key_services` (it names
`vera-gemini`) and `traits`, keep `main`'s `vera-gemini` row **and** this PR's
`cloudflared` row, then append `public-ingress-tunnel` to `traits`. The two
service rows cannot collide: `cloudflared` has no port by definition, and
`firecrawl-local:3002` / `vera-gemini:1965` stay distinct, so the duplicate-port
assertion in `lib/inventory.nix` still passes.

Two facts the triage corrected in this page itself, both stale-premise rather
than conflict:

1. **The doc still argued the tailnet join was undeclared**
   (`tailscale = false`). `main` declares it true with the address, so the
   boundary paragraph above now says the opposite: the tailnet is the declared
   ingress, this tunnel is public-only.
2. **The declared capsule is enrolled, in the *user* manager.** `inventory.toml`
   on `main` records `vera-gemini` `:1965`, and on vera it answers. The unit is
   `vera-gemini.service` under `systemctl --user` (fragment
   `~/.config/systemd/user/vera-gemini.service`, linger on for `dev`), enabled
   and active since `2026-12-12T20:21:21Z`; agate 3.3.25 binds
   `100.114.16.46:1965` and nothing else. A gemini request for
   `vera-elven-goddess.cloudforest-kardashev.ts.net` over that socket returns
   `20 text/gemini;lang=en` and the capsule's index. This page's first reading
   said "not enrolled" because it asked the *system* manager: `sudo systemctl
   is-enabled vera-gemini` answers `not-found` for a user unit, and `ss` run
   before the capsule came up showed no listener. Both were scope-and-time
   errors on the same fact, not an absence of one — read a user unit with
   `systemctl --user` before concluding a declared service is missing.

Disposition: resolve `inventory.toml` by union (recipe above), keep `bf41d5d9`'s
four note corrections as they stand, mark ready, and let the operator merge.
Nothing here is merged or closed by this triage, and no `nixos-rebuild` was run
— vera is `kind = "external"`, so there is no host to switch.
