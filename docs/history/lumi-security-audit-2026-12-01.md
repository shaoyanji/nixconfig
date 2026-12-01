# lumi security audit — 2026-12-01

Read-only audit of lumi (Debian 12 NAT VPS, 961 MiB, standalone Home Manager),
plus the two scoped changes that came out of it (sudo lane `59a64389`, ssh-fleet
module). **Nothing here is current truth** — the note
`lumi-security-audit-2026-12-01` in `AGENTS.nix` holds the decisions.

## What was checked, all read-only

`sshd -T` effective config, `/etc/ssh/sshd_config.d/*`, ufw status and rules,
`unattended-upgrades` config + `apt list --upgradable`, `/etc/passwd` +
`passwd -S` per privileged account, wtmp/lastlog login history, systemd failed
units (system + user), timer calendar, per-unit hardening directives of the user
services, process environments vs argv for secret material, tailscale
serve/funnel state, loginctl linger, polkit policy files, logind session table,
`dpkg` kernel package inventory vs `uname -r`.

## Listening surface (the actual question)

Measured with `ss -tlnp` / `ss -ulnp` as devji; root-owned sockets show no
process name without root — attribution limits are stated per line.

| Socket | Bind | Reachable off-host? |
| :--- | :--- | :--- |
| sshd `:22` tcp | wildcard v4+v6 | **Yes — the only one.** ufw allows it; key-only auth, no root, no passwords, fleet user CA trusted. NAT forward 10033 lands here too. |
| tailscaled `41641` udp | wildcard | Yes by design — WireGuard transport; only mesh peers can complete a handshake. |
| tinyproxy `8470` tcp | tailscale IP only | Tailnet only — unreachable from the public interface. |
| `45350`, `33290` tcp | tailscale0 addresses only | Tailnet only; root-owned, unattributable as devji. |
| traefik `8080`, darkhttpd `8081`, firecrawl `3002`, zeroclaw `42617`, agy `42179`/`42821`, `20241` tcp | `127.0.0.1` | Loopback only — not reachable even from the tailnet. |
| high-port udp `48224`/`50894`/`37631`/`59183` | wildcard, unconnected | Root-owned, unattributable as devji; consistent with tailscaled STUN/DERP probing. No service answers on them; flagged, not resolved. |

Public ingress besides ssh: cloudflared is outbound-only (the tunnel reverses
the direction; nothing listens publicly for it). No tailscale serve or funnel
was configured at audit time.

## Config files read (mtime at audit time)

| File | mtime |
| :--- | :--- |
| `/etc/ssh/sshd_config.d/00-lumi-hardening.conf` | 2026-11-27 06:22 |
| `/etc/apt/apt.conf.d/20auto-upgrades` | 2026-11-27 06:23 |
| `/etc/apt/apt.conf.d/50unattended-upgrades` | 2022-12-31 (stock) |
| `/etc/systemd/system/cloudflared-lumi.service` | 2026-11-27 05:32 |
| `/etc/sudoers.d/90-devji` | 2026-12-01 09:36 (the pinned lane landing) |
| `/home/devji/.ssh/authorized_keys` | 2026-12-01 09:27 (HM-managed) |
| `/etc/cloudflared/lumi.env` | unreadable to devji — correct, it carries the tunnel token |

## What the audit did not change

No package installed or removed, no unit touched, no firewall rule edited, no
key added to or removed from any `authorized_keys` on lumi (the vera key install
happened on vera, not here), no reboot, no loginctl change. The two changes that
did land are repo-side and separately gated: the pinned sudoers lane and the
ssh-fleet client module.

## Reboot runbook — an OPERATOR step, not an agent step

**Why this lane cannot do it, measured:** `systemctl reboot` as devji fails
`Call to Reboot failed: Access denied` in every tried shape — direct, and inside
a real `Active=yes` localhost ssh session. Multiple concurrent logind sessions
escalate the polkit action to `reboot-multiple-sessions`; even read-side
`CanReboot` is denied for this user. The pinned sudo lane is apt-only, devji's
password is locked, and that is exactly the intended posture: a devji process
cannot reboot an internet-facing box.

**Operator pre-checks:**
1. Outside the fleet quiet window 03:00–05:30.
2. `systemctl --user list-timers` — no lane mid-run (hm-update, memory-sync).
3. Note that tunnels and agent panes die for the duration (minutes).

**Operator command** — either:
- provider web panel reboot button, or
- serial console as `administrator`, then `sudo reboot` (this also field-tests
  the approved breakglass and provides the root shell for the
  `administrator` authorized_keys review in the same sitting:
  `sudo ls -la /home/administrator/.ssh/` +
  `sudo cat /home/administrator/.ssh/authorized_keys`).

**Post-checks (any session, no root):**
1. `uname -r` must print `6.1.0-57-amd64` (was `6.1.0-28-amd64`).
2. `systemctl list-units --failed` empty; `zeroclaw-health` and
   `firecrawl-health` both `status ok`.
3. `ssh lumi` from a fleet host answers; `ssh vera` chain reaches a shell.
4. Evidence lines land in the note, which then closes.
