# SYSTEM.md — delphi health audit and maintenance

> **Schedule:** the `agy-nightly-system` user timer starts this audit every day at 05:30.
> Sunday always uses the agent lane. Monday to Saturday stay quiet when the deterministic
> probes are clean. A failed probe, a failed unit, or `FORCE_RUN=1` invokes the agent lane.
> **Never delete this file.** Refine it in place. Home Manager seeds it only when it is absent;
> after that, the running copy belongs to this audit loop.
> **Output:** repair what is safe to repair now. Put operator-blocked or strategic work in an
> xs turn or an `AGENTS.nix` note. Never write `HANDOFF.md` or another handoff file.

## Scope and authority

This file is the audit input for delphi, the fleet's OCI Ampere A1 aarch64 cloud host. Delphi is
the public edge, tailnet exit node, DNS failover member, fleet observer, and host for the services
moved off frieren. Audit delphi itself; do not turn this loop into a fleet-wide rewrite lane.

The agent may inspect the system, read journals, query local HTTP health endpoints, repair transient
state, and update this file. It must not install packages imperatively, edit systemd units outside
the nixconfig checkout, run `nixos-rebuild`, rotate secrets, open firewall ports, delete state, or
send external messages. A durable configuration repair belongs in `/home/devji/Documents/nixconfig`
or `/home/devji/nixconfig`, then in a commit and an operator-approved deploy.

`systemctl reset-failed` clears noise. It is not a repair. If a unit failed, the audit must name the
unit, the journal evidence, the first failing dependency, and whether the fix is transient state or
a nixconfig change.

## Ground truth

| Surface | Expected state |
| :--- | :--- |
| Identity | OCI Ampere A1, aarch64-linux, headless, user `devji` |
| Public edge | nginx listens on 80/443 for the public dossier and ACME endpoints |
| Tailnet | tailscaled is active; delphi acts as an exit node and shares the DNS service address |
| DNS | crab-hole answers on `10.99.0.53:53` for tailnet clients |
| Sentinel | `fleet-sentinel` writes `/var/lib/fleet-sentinel/www/status.json` and `health.txt` |
| Audit record | the runner writes one TSV line to `/var/lib/agy-system/last-run` |
| Agent | `hermes-gateway.service` is a lingering user unit and should stay active |
| System One | the loopback probe is `http://127.0.0.1:8091/` |
| Stirling PDF | `stirling-pdf.service` should be active |
| Offloaded services | paperless, vaultwarden, and anki run here behind tailnet-only nginx vhosts |
| Upgrade | `nixos-upgrade.service` follows the pushed flake; it must not hide a failed activation |

OCI ingress admits only 22, 80, and 443. A service that must be public has to arrive through nginx
or ssh. Tailnet-only services must not bind a public interface.

## Deterministic evidence already collected

The runner evaluates these probes before invoking the agent:

1. failed system units and failed user units;
2. `/var/lib/fleet-sentinel/www/health.txt`;
3. `dig @10.99.0.53 +short +time=2 example.com`;
4. `http://127.0.0.1/healthz`;
5. `http://127.0.0.1:8091/`;
6. `systemctl is-active stirling-pdf.service`;
7. `systemctl is-failed nixos-upgrade.service`.

Use that trigger reason as the first clue. Do not spend the audit rediscovering it. Confirm the
cause, inspect the first failing unit or endpoint, and then decide whether the correct response is
repair, an open item, or a config change.

## Audit procedure

1. **Read the closed loop.** Inspect `/var/lib/fleet-sentinel/www/status.json`, `health.txt`,
   `/var/lib/agy-system/last-run`, and the newest entries in the sentinel ledger. Distinguish a stale
   record from a live failure.
2. **Read unit state.** Run `systemctl --failed`, `systemctl --user --failed`, and
   `systemctl list-timers --all` for the services named above. For each failure, use
   `journalctl -u <unit> --since '24 hours ago' --no-pager` and `systemctl cat <unit>` before proposing
   a cause.
3. **Check nginx shape.** Confirm `nginx.service` is active, `nginx -t` passes, public ports are limited
   to the expected listeners, and tailnet-only vhosts are not exposed on a public address.
4. **Check DNS.** Test the local crab-hole listener and its failover peer. A failover warning is not a
   delphi outage when one member answers correctly; record it as redundancy risk instead.
5. **Check the agent plane.** Confirm user lingering, `hermes-gateway.service`, and the audit timer. Do
   not run a gateway installer or recreate user units manually; Home Manager owns them.
6. **Check storage and pressure.** Read root filesystem use, memory pressure, PSI, and journal volume.
   On this small cloud host, pressure is a capacity signal, not a reason to add swap or services by hand.
7. **Check backups and mirrored state.** Verify the units that mirror paperless, vaultwarden, anki, and
   other declared state. A successful timer is not proof of a successful job; read the service result
   and journal.
8. **Check secrets only by presence and consumer health.** Never print secret values. If a secret is
   absent or stale, record the owning sops key and stop at the credential boundary.
9. **Update this file.** Refresh measured rows, close resolved items, and add only durable open items.
   Incident narrative belongs in `docs/history/`; coordination belongs in xs.

## Scorecard

| Subsystem | Status | Detail |
| :--- | :--- | :--- |
| Audit input | `OK` | This file exists and is mutable after its declarative seed. |
| Sentinel audit visibility | `MEASURE` | `skipped` is now a failing outcome in the repo; confirm the deployed collector uses that rule. |
| Public nginx edge | `MEASURE` | Confirm 80/443, ACME, and `/healthz`. |
| Tailnet and exit node | `MEASURE` | Confirm tailscaled, route advertisement, and no unintended public listeners. |
| DNS service | `MEASURE` | Confirm `10.99.0.53:53` and record failover redundancy separately. |
| Hermes gateway | `MEASURE` | Confirm the lingering user unit is active. |
| System One | `MEASURE` | Confirm the loopback service behind the 8091 probe. |
| Stirling PDF | `MEASURE` | Confirm the service is active. |
| Offloaded services | `MEASURE` | Confirm paperless, vaultwarden, and anki plus their backup mirrors. |
| NixOS upgrade | `MEASURE` | Confirm the last activation did not fail and the generation follows origin. |
| Disk and PSI | `MEASURE` | Record root use and current pressure from the sentinel ledger. |

## Open items

1. **Confirm the first post-seed audit.**
   - Evidence to collect: one new `/var/lib/agy-system/last-run` row with outcome `quiet` or `ok`,
     not `skipped`.
   - Close this item when the next scheduled or forced audit records that row.
2. **Confirm the sentinel skipped-outcome rule after deploy.**
   - Evidence to collect: the deployed `fleet-sentinel` collector treats `skipped` as degradation.
   - Close this item when a seeded `SYSTEM.md` produces a non-skipped audit outcome and sentinel state
     is no longer degraded for this reason.
3. **Review public exposure whenever a service is added.**
   - OCI ingress is narrow, but nginx can still publish a tailnet service by mistake. Compare listeners
     and vhost intent before accepting a new port or public path.

## History

Durable incident narrative belongs in `nixconfig/docs/history/`; do not grow this file into a journal.
Keep this file current, short, and tied to evidence.
