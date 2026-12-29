# frieren — operator manual

> The pointer for the live fleet mainframe, and for everything else.
> Design rationale is the note record (`task ops:notes`); what happened is the turn log
> (`task agents:xs:list`); agent routing is `AGENTS.md`; the sentinel runbook is the
> `fleet-sentinel` skill. Live truth is `ss -tlnp`, `systemctl status <unit>` and
> `task ops:health` — never this page.

## 1. Identity and access

Role, status, kind, LAN and tailnet addresses and every hardware field are compiled and
belong to no markdown file: read the generated host card (`docs/generated/hosts/frieren.md`,
built by `lib/docs.nix` and served by the docs site) or ask
`nix eval --json .#inventory.hosts.frieren | toon -e`.

What the registry does not hold, and this page therefore keeps:

- DNS: Pi-hole + unbound here; wildcard `*.frieren.lan` → `192.168.3.25`.
- SSH: `ssh frieren`, CA-signed user certs (`ssh.ca.enableClient`).
- Storage: `/srv/data` ↔ `/Volumes/data` (bind mount + NFS export; `docs/storage-taxonomy.md`).
- Watchdog: the battery is the UPS; UPower clean poweroff at 5 %.

The tailnet address is the only dual-homed identity.

## 2. Service inventory

The unit, port and reach tables are compiled, not kept here. Per host: `nix eval --json .#inventory.hosts.frieren | toon -e`
and `docs/generated/fleet-services.md` (every registry port, `network.links` endpoint and
`software.services` entry, built by `lib/docs.nix`). Live listeners: `task checks:ports`,
`ss -tlnp`, `systemctl status <unit>`. Services also run on **delphi** and **eisen**; read their cards.

## 3. The closed loop, and the agent context

`fleet-sentinel` records failed units, the watched oneshots, generation age, disk and PSI
every 15 min into `/var/lib/fleet-sentinel/ledger.jsonl` and `status.json`, and renders
`sentinel.frieren.lan`; gatus asserts `[BODY].state == ok` and pages through the SimpleX
bridge after three failures. Read it before blaming a host:

```bash
task ops:health            # exit 1 when degraded
task ops:ledger:toon       # TOON projection, fewer tokens
task ops:sentinel:status   # timer + last run
```

The failure modes, the branches (`failed-units`, `unit-failed`, `generation-stale`,
`disk-high`) and the recovery commands are the `fleet-sentinel` skill.

Agent context is compiled, not written down: `.#agentSkills`, `.#agentsNotes`,
`.#knowledgeGraph`. Query with `task ops:kg`, `task ops:ask Q="…"` (deterministic and
offline — no model in the path; `KG_DECIDE_ALWAYS=1` opts into one as an agreement check)
and `task ops:context`. `task ops:bench:kg` is the re-runnable evidence for that routing
choice, and the `knowledge-base` skill says which store answers what. `~/AGENTS.md` is
`.#homeAgents.<host>` (a store symlink); there is no Python generator left to keep in sync.

## 4. The trap worth knowing

A successful `nixos-upgrade` with no new generation looks healthy. `system.autoUpgrade`
builds from the pushed GitHub flake, so a dirty-tree local switch is reverted by the 04:00
run, and `generation-stale` is the only signal that notices:

```bash
journalctl -u nixos-upgrade -n 40 --no-pager | grep -E 'unpacking|new configuration'
git -C /Volumes/data/projects/nixconfig rev-parse HEAD
```

## 5. Desktop integration (DMS / Niri)

The proposed DMS widget would read `http://127.0.0.1:80/sentinel/status.json` — state, generation age, the
first two reasons — with palette `ok #a6e3a1`, `degraded #f38ba8`, accent `#89b4fa`, one
notification on transition and one on resolution, never per poll. It is the `p5-dms-widget` proposal in the note record; until then `task ops:health` is the desktop-agnostic path.

## 6. Runbooks

```bash
task infra:rebuild:nixos               # local: NO pre-flight gate, the switch is the build
task infra:deploy:host:<host>          # remote: gate → plan → apply → validate
task infra:warm:cache                  # all managed hosts → harmonia
task checks:restic:drill               # backup: on-demand check + sampled restore
nas-recover                            # canonical NAS mount recovery
```

Do not rebuild in the 03:00–05:30 window, do not start a second `nixos-rebuild`, and check
`pgrep -af 'nix build .*nixosConfigurations'` for an orphan before retrying. Deploy,
rollback, journald `UNIT` defaults, store maintenance and the sops planes are the `infra`
skill plus `.agents/deploy/hosts/*.md`.

## 7. Known limits

- Sentinel collectors run on frieren, delphi and poseidon and push into frieren's ingest; fleet-wide coverage remains `p1-sentinel-push` (IN FLIGHT).
- DNS has two members (HC-3): frieren primary, minyx backup behind `192.168.3.50`.
  `checks:dns:failover` probes the VIP, so it names a real owner only from the LAN's L2.
- Mosquitto is off since 2026-11-09 after a zero-client week; re-enable it with the ESP32/Zigbee layer rather than treating HC-5 as a live broker.
- `cassini` is preserved/dormant and its darwin projection passes eval; `minyx` is active as DNS failover, with under-voltage/throttling recorded in its inventory notes.
- Uptime Kuma is retired; gatus on delphi is the declarative monitor.

## 8. Where to go next

| Question | Command / file |
| :--- | :--- |
| Is anything degraded? | `task ops:health` |
| What happened recently? | `task agents:xs:list LIMIT=20`, `task ops:ledger` |
| What is being proposed? | `task ops:notes KIND=proposal` |
| What is open? | `task ops:notes KIND=open`, `task ops:notes KIND=handoff` |
| What can an agent do? | `task ops:skills`, `.agents/README.md` |
| Why does this host exist? | `nix eval --json .#inventory.hosts.frieren \| toon -e` |
