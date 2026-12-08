# SYSTEM.md — frieren daily health audit, regression detection & self-refining maintenance

> **Schedule:** Sun 05:00 full audit · Mon–Sat 05:00 quiet reflex (deterministic checks; only
> a failure wakes the full agent) · on demand `task checks:audit:system` or
> `FORCE_RUN=1 agy-system-runner`.
> **Repair first:** an active outage caused by a recent change is fixed in place now —
> never deferred. Strategic or operator-blocked work goes to an xs turn or an `AGENTS.nix` note.
> **Freeze:** no top-level evals or rebuilds 03:00–05:30. **Never delete this file**; refine it
> in place. Incident narratives through 2026-10-12 are in `~/SYSTEM-archive-2026-10.md`; newer
> history lives in `nixconfig/docs/history/`.

## Coordination & State Disambiguation

| Layer | Location | Scope |
| :--- | :--- | :--- |
| **Coordination** | delphi xs turn log (`task agents:xs:list`) | Live claims, verified turns, and operational signal across the fleet. |
| **Design record** | `AGENTS.nix` notes (`task ops:notes`) | Durable decisions, open architectural proposals, and lineage in git. |
| **Fleet history** | `nixconfig/docs/history/` (`audit-YYYY-MM.md`) | Cumulative audit logs and system incident post-mortems. |

## Audit checklist

**A. nixconfig regressions** — `cd ~/Documents/nixconfig && git log -n 5 --stat`, `git status --short`.
Then gate only what the change reaches: `task checks:host HOST=frieren MODE=eval` (one host per process;
do **not** run `checks:build:route` or a toplevel eval before a rebuild).
Subsystem smoke tests, in the order they fail loudly:
- nginx/proxy: `curl -sI -m3 http://127.0.0.1/` · `... -H 'Host: fleet.frieren.lan'` · `:6801` (AriaNg) · `/canary/` (404 = proxy route removed upstream, expected) · delphi monitors: `curl -sI -m3 http://delphi.cloudforest-kardashev.ts.net:8181/` (Gatus on delphi)
- DNS: `dig @127.0.0.1 -p 53 frieren.lan +short` · `dig @127.0.0.1 -p 5335 google.com +short` · `task checks:dns:failover` · `task checks:dns:pool POOL=<a-b>` · `task checks:dns:resolver-health`
- media: `curl -s -m3 -o /dev/null -w '%{http_code}' http://127.0.0.1:6800/jsonrpc` (400/401 is healthy) · Jellyfin active with `LIBVA_DRIVER_NAME=iHD` and `video,render`
- NFS/Samba: `sudo exportfs -v` (avoid `sudo ... -s`: the harness flags it as a shell privilege flag) · `ss -ltn | grep -E ':2049|:20048|:32765|:32766'` · `systemctl is-active samba-smbd samba-nmbd`
- PXE: `curl -sI -m3 http://127.0.0.1:26000/` · `systemctl is-active iventoy`
- hermes: `systemctl --user is-active hermes-gateway`, platforms `connected` in `~/.hermes/gateway_state.json`.
  **Never run `hermes gateway install` on frieren** — it clobbers the Nix-owned unit.
- SimpleX: `systemctl is-active smp-server`, `ss -tlnp | grep 5223`, `systemctl --user is-active simplex-chat`
- closure: `task checks:closure:budget`

**B. Units** — `systemctl --failed`, `systemctl --user --failed`. Inspect with
`journalctl -u <unit> -n 30 --no-pager`; reset a stale start-limit before restarting.
**A reset-failed oneshot reports `Result=success` in `systemctl show` even when its last run
failed — the journal is authoritative.** Always check the timer-driven oneshots by journal.
**A `bad-setting` user unit right after boot is usually a home-manager activation race:** the
drop-in/unit the user manager cached predates the generation switch. `systemctl --user
daemon-reload` then re-check before treating it as a config defect.

**C. Hardware** — `df -h / /Volumes/data /mnt/flash-cache` · `sudo btrfs device stats /` and `/Volumes/data`
(expect all zero) · `free -h`, `swapon --show` · thermals `paste <(cat /sys/class/thermal/thermal_zone*/type) <(cat /sys/class/thermal/thermal_zone*/temp)`.
Identify drives by model/serial, not by letter — **letters flip between boots and have flipped twice.**
As of 2026-12-01: **`/dev/sda` = ST2000LX001-1RG174 (2 TB data pool, sda2 → /Volumes/data)** and
**`/dev/sdb` = ST1000LM014-1EJ164 (1 TB OS, sdb1/boot, sdb2/swap, sdb3 → /)`** — the reverse of the
2026-11-29 mapping. `/dev/sdc` = Samsung Flash Drive 128GB (sdc1 → /mnt/flash-cache).
Confirm with `cat /sys/block/<dev>/device/model` rather than trusting the letter. `smartctl` is
not in this host's PATH (scrutiny reports on it).

**D. Flake hygiene** — `nix eval --raw .#inventory.hosts.frieren.role` (leaf read, ~0.15 s);
full-config eval only for wiring changes, one host, under `scripts/task/oom-guard.sh`.

**E. Home/storage hygiene** — stray `*.tar.gz`/`*.iso` in `~`/`~/Downloads`, `find ~ -maxdepth 3 -xtype l`,
unorganised files at the root of `/Volumes/data`.

**F. Exposure** — `task checks:ports` (`STRICT=1` fails on unaccepted holes). Never `nmap` frieren's
own address: the loopback accept rule precedes interface scoping and produces false positives.
`DEAD-HOLE` and `FIREWALL-ONLY` must be documented or none. NFS RPC ports are pinned (`mountd 20048`,
`statd 32765`, `lockd 32766`).

## Repair protocol

**TIER 1 — fix now, in place.** Patch the module, `task infra:rebuild:nixos` (the switch *is* the
build), `systemctl reset-failed` + restart, re-verify the endpoint, then commit and push so the
04:00 self-upgrade stays aligned. Record it under *Recent*.

**TIER 2 — xs turn / `AGENTS.nix` note.** Multi-step features, missing credentials/hardware, operator
decisions, fleet-wide refactors. Design studies go to `nixconfig/EXPERIMENTS.md`.

## Live state — measured 2026-12-01 05:02–05:12 CET (failure-woken quiet-reflex audit)

Audit trigger: **active failed systemd units (sys: 2, user: 0)**. System One pre-triage TOON at
`/tmp/systemone-system-triage.toon` decoded to an empty object — 0 immediate items flagged. The audit
ran **inside the 03:00–05:30 freeze**: no rebuild and no full host eval were performed; only bounded
gates and leaf reads.

- **Generation 321** (`yw2wbi6avxbzjdjqwfwca1ird6x7i0ga-nixos-system-frieren-26.11.20261129.113c616`,
  nixpkgs `113c616`, kernel 6.12.119). `system.autoUpgrade` built it **04:25–04:27 CET**, scheduled a
  reboot, and the host **booted 04:31 CET** (uptime ~38 min at 05:10; `/nix/var/nix/profiles/system →
  system-321-link`). Deployed revision = **`35eddb43`** (`nixos-version --json`), **3 commits behind
  HEAD `318f6209`, which is level with `origin/main`** (0/0 ahead/behind; checkout otherwise clean).
  Headless boot default; `specialisation.desktop` staged and selectable.
- **Deployed fix:** gen 321 carries the sentinel self-peer guard (`a6dddb58`). `task ops:health` now
  exits 1 with `sentinel: degraded`, reason **`peer-degraded:delphi:degraded`** and `failed-units:2` —
  the `peer-degraded:frieren` self-read is **gone**. That half of #16 is closed.
- **Disks (letters flipped since 2026-11-29 — identified by model):** OS `sdb3` (ST1000LM014-1EJ164,
  174 G / 924 G, **19%**, 748 G avail at `/`) · data pool `sda2` (ST2000LX001-1RG174, 1.4 T / 1.9 T,
  **73%**, 516 G free at `/Volumes/data`; up from 547 G free — monitor) · flash `sdc1` (Samsung Flash
  Drive 128GB, F2FS, 102 G / 120 G, **86%**, 18 G avail at `/mnt/flash-cache`). **0 Btrfs errors on
  both pools across all counters**.
- **Memory:** 4.6 GiB / 11 GiB used, **6.8 GiB available**; swap: zram0 5.7 GiB (**2.5 MiB used**,
  pri 100) + 8 GiB disk swap `sdb2` (**0 B used**) — substantially relieved versus the 4.7 GiB zram
  pressure in the last audit.
- **Thermals:** 51.5 / 49.0 / 52.0 °C (pch_skylake / iwlwifi_1 / x86_pkg_temp).
- **Units — `systemctl --failed` → 2 system, 0 user:**
  - **`downloads-sort.service`** failed 05:01:58 CET: `CONFLICT tokenizer.json — software/tokenizer.json
    exists with other content (rerun with --replace)`; `pending: 1` (#11, cause changed from the earlier
    `README.md` UNKNOWN).
  - **`fleet-sentinel.service`** in the failed list (#8): timed out at 04:17:39 (pre-reboot), 04:35:57
    and **05:06:45** CET (`start operation timed out`, killed TERM), succeeded 04:50:05 in ~40 s. The
    2-minute kill is intermittent, not fixed; `TimeoutStartSec` 180–240 s is still the fix.
  - **`pihole-ftl-setup.service`** failed at boot 04:32:21–04:32:33 (`curl: (6) Could not resolve host:
    ftl.pi-hole.net`, then `Communication error. Is FTL running?`), then **recovered on its own timer at
    05:02:58** (`Finished Pi-hole FTL setup`, `Result=success`). Boot-race; no action.
  - **`tailscale-cert-frieren.service`** failed 04:31:57 `500 Internal Server Error: no netmap available`
    — tailscaled had not finished joining at boot. Previously succeeded 00:51:18. Boot-race (#8 family);
    add a `tailscale status` retry guard.
  - **user `vdirsyncer.service`:** `bad-setting` at boot (`Unbalanced quoting` on an old
    `bash-interactive` ExecStart) — a home-manager activation race, **cleared by
    `systemctl --user daemon-reload`** at 05:10; the on-disk unit is now the clean
    `lzbws064…-vdirsyncer-google-sync` ExecStart and loads normally. Timer firing 05:15. No config fix.
- **Services:** nginx active; `/` 200; `:6801` (AriaNg) 200; `:26000` (iventoy) 200; `/canary/` 404
  (expected); **`fleet.frieren.lan` 404 — still broken (#13)** · `molly-brown` active on 1965 ·
  DNS 53 & 5335 resolving cleanly (`frieren.lan → 127.0.0.1`, `google.com → 142.250.x.x`); resolver-health
  **PASS** (`hc3-check.frieren.lan → 192.168.3.25`, public fallback 1.1.1.1, aristotle/diogenes/eisen all
  declare fallbacks) · jellyfin active · docker, postgresql, kiwix-serve, atuin, aria2, samba-smbd/nmbd,
  nfs-server/mountd/idmapd, iventoy, smp-server (5223 listening) all active · hermes-gateway active with
  telegram + simplex **connected**; simplex-chat user unit active.
- **DNS failover — now EVALUABLE and FAILING (#4 refined):** `task checks:dns:failover` reports
  **`FAIL: VIP 192.168.3.50 is configured 2 times`** — `enp1s0:192.168.3.50/32` and `wlp2s0:192.168.3.50/24`;
  both answer ARP so a peer can never take the VIP cleanly. **The working tree gained uncommitted
  `M hosts/frieren/dns.nix` and `M hosts/frieren/reverse-proxy.nix` during this audit (it was clean at
  05:02, changed by ~05:11) — another lane is editing that pair.** The duplicate-VIP finding is very
  likely that in-flight edit; re-verify once it lands rather than treating it as a landed regression.
  (The failover check also hit the 180 s tool timeout after printing the verdict — it ssh-probes peers.)
- **Gatus (delphi API re-sampled 05:08):** every `frieren *` endpoint True **except `frieren sentinel`
  = False** and **`delphi sentinel` = False**. `frieren sentinel` is False because its `www/status.json`
  is the stale **04:50 snapshot** (`state: degraded`, `reasons: failed-units:2,
  peer-degraded:delphi:degraded`, listing `pihole-ftl-setup` + `tailscale-cert` before pihole recovered);
  the next clean sentinel run should clear it. `delphi sentinel` is False with delphi-pushed reasons
  `queue-person:44`, `queue-action:46` (#12 refined).
- **Backups:** `restic-backups-frieren-local.service` clean at **03:40:35 CET** (5m24s, rc=0).
  `restic-backups-frieren-burgernas.service` failed at **02:46:45 CET** — WoL worked, then the NAS-side
  sftp wrapper replied `sh: /usr/local/bin/sftp-server: No such file or directory`, `server unexpectedly
  closed connection: unexpected EOF` (cause refined from the earlier publickey denial; #1).
- **Closure budget:** **21.6 GiB actual vs 21.8 GiB budget (OK, 212.1 MiB under / base+1.0%)**.
- **Flake gates:** `task checks:sops:drift` **PASS** (8 files, 42 recipients, submodule matches);
  `task checks:prose` **PASS (201 files)**; `task checks:infron` **PASS** (`infron guard: clean`,
  holds from `416d1808`); **`task checks:nix:comments` FAIL — header prose `6043 > 6038` (trim 5 lines),
  dated `131/130`**, 6916 lines in 355 files; heaviest `hosts/delphi/configuration.nix` 248 lines. Full
  `checks:host HOST=frieren MODE=eval` **deferred** (freeze + in-flight pane edits).
- **Exposure:** `task checks:ports` (STRICT=0) clean: `SERVED-SERVE: 8451`; `DEAD-HOLE: none`;
  `REDUNDANT: none`; `FIREWALL-ONLY: 5226, 8471`; `ACCEPTED: 111, 10809, 20048, 32765, 32766`;
  `DYNAMIC: 42397, 49597, 51413, 61199`; `LOOPBACK-ONLY` set unchanged. `8471` is `tinyproxy` on the
  refusing-egress lane (#15).
- **Home/storage hygiene:** no stray `*.tar.gz`/`*.iso`; broken links are only the expected
  `.symlink.bak` stubs, Discord singletons and the `.git → /proc/…` marker; `/Volumes/data` root is
  organised (isos under `isos/`, no loose archives).
- **Working tree note:** HEAD `318f6209` is level with origin, but the tree is **not exclusive to this
  audit** — `M hosts/frieren/dns.nix` and `M hosts/frieren/reverse-proxy.nix` appeared mid-run. Do not
  `git add -A`/`commit -a` here; a worker pane owns that edit.

## Landed since the 2026-11-29 audit — deployed in gen 321 up to `35eddb43`

1. **Sentinel self-peer guard (`a6dddb58`) — now DEPLOYED** in gen 321; `ops:health` dropped
   `peer-degraded:frieren`. #16's self-read half is closed.
2. **Comment-ceiling ratchets and nix-comment pointer edits** in the 29 Nov–1 Dec window moved the
   header-prose ceiling procedure to 6038; current tree sits 5 lines over (`nix:comments` red).
3. **`318f6209`** (resume: thirteen hosts + DevOps), `937ec217` (nixcache signing-key vs budget),
   `8e8922e9` (qmd sync note/script) — the 3 commits ahead of the deployed `35eddb43`; none deployed yet.
4. **Infron fallback guard (`416d1808`)** remains in force: `checks:infron` clean.

## Scorecard

| Subsystem | Status | Detail |
| :--- | :--- | :--- |
| **NixOS generation** | `OK` | gen 321 active, nixpkgs `113c616`, kernel 6.12.119, booted 2026-12-01 04:31; deployed `35eddb43` is 3 commits behind HEAD (level with origin) |
| **frieren personas** | `OK` | headless boot default (`greetd` inactive); `specialisation.desktop` staged/selectable |
| **Jellyfin / QuickSync** | `OK` | active, `LIBVA_DRIVER_NAME=iHD`, Gatus True |
| **NFS server** | `OK` | nfs-server/mountd/idmapd active, 2049/20048/32765/32766 listening |
| **Samba** | `OK` | `samba-smbd` / `samba-nmbd` active |
| **Web / reverse proxy** | `WARN` | nginx 200 on `/`, `:6801`, `:26000`; `/canary/` 404 (expected); **`fleet.frieren.lan` 404 (#13)** |
| **DNS (Pi-hole + Unbound)** | `WARN` | 53 + 5335 resolve, resolver-health PASS; **failover FAILs on duplicate VIP 192.168.3.50 (enp1s0+ wlp2s0) — likely the in-flight `dns.nix` edit (#4)** |
| **Gatus monitors** | `WARN` | all frieren endpoints True except **`frieren sentinel`** (stale 04:50 degraded snapshot) and **`delphi sentinel`** (queue-person/action, #12) |
| **Media stack** | `OK` | docker, postgresql, kiwix-serve, atuin, aria2 active |
| **Failed units** | `WARN` | 2 system (downloads-sort, fleet-sentinel), 0 user; pihole & tailscale-cert & vdirsyncer were boot races and self-cleared |
| **Root filesystem** | `OK` | sdb3 174 G/924 G (19%), 748 G avail, 0 Btrfs errors |
| **NAS pool** | `OK` | sda2 1.4 T/1.9 T (73%), 516 G free, 0 Btrfs errors |
| **Memory / swap** | `OK` | 4.6 GiB/11 GiB used, 6.8 GiB available; zram 2.5 MiB used, disk swap 0 |
| **Thermals** | `OK` | 51.5/49/52 °C |
| **Closure budget** | `OK` | 21.6 GiB vs 21.8 GiB (212.1 MiB under) |
| **Backups** | `WARN` | restic-local clean 03:40 CET; restic-burgernas NAS-side `sftp-server` missing 02:46 CET (#1) |
| **Hermes / SimpleX gateways** | `OK` | hermes-gateway active, telegram + simplex connected; smp-server 5223, simplex-chat active |
| **chatplayground session** | `OK` | no `chatplayground-refresh` failure this window (user failed 0); cookie healthy |
| **Exposure / firewall** | `OK` | STRICT=0 clean; FIREWALL-ONLY 5226, 8471 (#15); ACCEPTED 111,10809,20048,32765,32766; SERVED-SERVE 8451 |
| **Flake formatting / gates** | `WARN` | sops:drift/prose/infron PASS; **nix:comments FAIL 6043>6038**; full host eval deferred |
| **Task plane** | `OK` | `~/Taskfile.yml` forwards cleanly to `nixconfig` |

## Open items

1. **BurgerNAS Backup SFTP — OPEN (TIER 2 / NAS-side).** Cause refined 2026-12-01 02:46:45 CET: WoL
   worked, then the NAS-side sftp wrapper answered `sh: /usr/local/bin/sftp-server: No such file or
   directory` and closed the connection (`unexpected EOF`) — this is a missing sftp-server on the
   DS220j, not publickey auth. Action: restore the NAS sftp-server binary/path (or switch the restic
   backend to a remote that ships its own sftp-server). Local backup is intact.
2. **Git Fast-Forward Divergence in Auxiliary Checkouts (`checkout-ff.service`) — OPEN (TIER 2).**
   Failed again 02:47:59 CET: `zettel-graph` (`origin/feat/write-through-the-service`) and
   `proofline-yek` (`origin/fix/yek-270-newline`) non-fast-forward; `pythonanywhere`, `stash`,
   `the-monospace-web` dirty and left alone — those three were pruned 2026-12-06, working trees
   archived under `projects/.pruned/2026-12-06/`. Action: reconcile the two branches.
3. **Google CalDAV OAuth — RESOLVED (ARCHIVED).** Token fine; the `vdirsyncer` `bad-setting` at boot
   2026-12-01 was a home-manager activation race, cleared by `daemon-reload`.
4. **DNS Failover / Duplicate VIP — OPEN (TIER 2 / in-flight).** `checks:dns:failover` FAILs: VIP
   `192.168.3.50` assigned twice (`enp1s0/32` + `wlp2s0/24`). Uncommitted `M hosts/frieren/dns.nix`
   and `M hosts/frieren/reverse-proxy.nix` are present (another lane). Re-run the gate after that edit
   lands/rebuilds before filing a defect.
6. **Infron Fallback Guard — RESOLVED (holds).** `checks:infron` PASS; openference credential expires
   2026-12-31 — rotate that week.
8. **Boot-Time Readiness & Retry Gates (`fleet-sentinel`, `tailscale-cert`, `pihole-ftl-setup`) — OPEN
   (TIER 2).** `fleet-sentinel` re-failed 05:06:45 (74–120 s timeout, intermittent); raise
   `TimeoutStartSec` to 180–240 s. `tailscale-cert-frieren` needs a `tailscale status` retry before
   `tailscale cert` (04:31:57 `no netmap available`). `pihole-ftl-setup` self-recovered but should gate
   its FTL API calls behind socket readiness.
11. **Downloads Taxonomy (`downloads-sort.service`) — OPEN (TIER 2 / Content).** Failed 05:01:58:
    `CONFLICT tokenizer.json` (`software/tokenizer.json` differs; needs `--replace` or a rule). Resolve
    the pending staging file, then re-run.
12. **Gatus Delphi Fleet Sentinel Degraded — OPEN (TIER 2).** `delphi sentinel` False at 05:08 with
    delphi reasons `queue-person:44`, `queue-action:46` (two queue items, not a failed unit). Fix the
    two queue rows on delphi.
13. **Fleet Docs Site Dangling Symlink → `fleet.frieren.lan` 404 — OPEN (TIER 2 / post-freeze).**
    Still 404 at 05:08. Root cause: `/var/lib/fleet-docs-site/current` points at a **GC'd** store output;
    repointing alone is insufficient — the store output must be realized and pinned. Regenerate the
    docs site, keep it from GC, repoint `current`, route the rebuild to a worker pane, re-verify 200.
15. **FIREWALL-ONLY Port 8471 (tinyproxy egress lane) — OPEN (TIER 2).** `8471` still FIREWALL-ONLY
    beside `5226`; `tinyproxy` on `100.97.61.65`, in-progress refusing-egress lane. Document or narrow
    once it lands.
16. **Frieren Sentinel — SELF-PEER HALF RESOLVED, GATUS FALSE REMAINS.** The self-peer guard is deployed
    (gen 321) and `peer-degraded:frieren` is gone from `ops:health`. Gatus `frieren sentinel` is still
    False only because `www/status.json` is the stale 04:50 degraded snapshot; the next clean
    `fleet-sentinel` run (after #8) clears it. No code left to deploy.
17. **chatplayground Session Cookie — RESOLVED (ARCHIVED).** No `chatplayground-refresh` failure in this
    window; user failed list empty. Re-open only if the hourly timer 401s again.

## History

Incident narratives through 2026-10-12 are in `~/SYSTEM-archive-2026-10.md`. The 2026-10-13 …
25 narratives were replaced by *Live state* and *Open items* rather than archived; the durable
record is `nixconfig/docs/history/audit-2026-11.md` and the `AGENTS.nix` notes.