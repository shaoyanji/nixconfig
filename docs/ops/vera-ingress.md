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

# 2. Carry the token as stdin, never as an argument
cloudflared tunnel token vera |
  ssh dev@vera 'sudo install -d -m 0750 -o root -g cloudflared /etc/cloudflared &&
    sudo sh -c "umask 027; cat > /etc/cloudflared/vera.env" &&
    sudo chown root:cloudflared /etc/cloudflared/vera.env &&
    sudo chmod 0640 /etc/cloudflared/vera.env'

# 3. On vera: the user, the binary, the units
sudo useradd --system --home /var/lib/cloudflared --shell /usr/sbin/nologin cloudflared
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
- **No `tailscale` change.** The tailnet join is undeclared on this host
  (`inventory.toml [hosts.vera.network] tailscale = false` while `tailscale0` is
  up) and this work does not flip it: a tailnet address would be a *different*
  ingress, and declaring one is its own change with its own proof.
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
