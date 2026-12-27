---
name: checks
description: "Pick me when validating the repo: Nix lint and format, sops drift, task-graph integrity, host evals, fleet health. Run it for CI, an audit or a deploy gate, never as a pre-rebuild ritual."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['checks', 'validation', 'nix', 'sops']
    related_skills: []
---

# checks — validation & health checks

Run validation and health checks for host configs and Nix code quality.

> **Rebuild rule (2026-10-19).** Do **not** run a checks task before a local
> rebuild. `infra:rebuild:*` / `infra:switch:*` evaluates and builds the host;
> a pre-flight check is a second evaluation for no extra proof. In particular
> `checks:build:route` forces the whole host toplevel (`drvPath`, `outPath`,
> `nix build --dry-run`) and is **CI/operator-only** — it is no longer wired
> into any switch (`ROUTE_CHECK=1` opts in deliberately). Checks are for CI,
> a deliberate audit, or a remote deploy gate — not a rebuild ritual.

## Quick checks

| Task | Description |
|------|-------------|
| `checks:quick` | Bounded repo HYGIENE: compiled inventory checks, task-graph integrity, nix lint, sops drift, modules.toml. **Evaluates no host config** — for that use `checks:host`. From a Hermes turn run it clean (`env -i HOME PATH TERM USER TMPDIR`): `~/.hermes/.env` exports the keys the nushell leg asserts absent |
| `checks:tasks` | Task-graph gate: `taskfile_graph.py` compiles the graph with yq (duplicate keys, dangling refs, include cycles, orphan shards, `internal: true`, MATCH arity, an exit code a summary promises but its script never emits) and its name set must equal `task --list-all --json`; the fixture `tests/taskfile-graph` must violate every bucket where it says it does, and contract-page citations must resolve |
| `checks:host HOST=<host>` | Use after editing a host or its chain. The native NixOS check builds a small assertion artifact under the OOM watchdog (~13 s, ~700 MiB). |
| `checks:hosts HOSTS="a b"` | A **named set**, ONE AT A TIME, fresh process + watchdog each. `HOSTS` is required — there is no default and no fleet sweep, by design |
| `checks:host HOST=… MODE=eval` | One host, **evaluated** rather than built — arch-independent, and the way to check an aarch64 or darwin host from x86_64 |
| `checks:flake` | Runs `nix flake check` only where the machine can hold it; **refuses below 16 GiB RAM** |
| `checks:inventory:compiled` | Tier-1 inventory checks: schema consistency, flake coverage, module injection |
| `checks:kg:iets` | Byte-for-byte parity, fast evaluator against nix, cold and warm — **two uncached full evals**, which is why `checks:quick` leaves it out |
| `checks:kg:canvas` | Builds `.#sites.fleet-docs-site` locally and proves the knowledge-graph canvas works: every node has a slice, no dangling slice links, and headless Chrome **clicks a node** and must land on `fleet / knowledge-graph / host:frieren` |

### The live HM leg only proves the host it runs on

`checks:host` ends with `hm-unit-gate --live-if-host`, which verifies the
**installed** user units — and reads them only where it runs, printing
`SKIP <host> (<want>) — this machine is <here>` anywhere else. So a green remote
gate says nothing about that host's live units; prove them on the host itself,
one bounded ssh:

`ssh -o BatchMode=yes -o ConnectTimeout=10 devji@<tailscale ip> 'cd ~/Documents/nixconfig && bash scripts/task/hm-unit-gate.sh --live-if-host <host>'`

Its `hm-unit-gate[live]: N unit file(s), 0 parse failure(s)` line is the proof it
ran. Which hosts have one is compiled, not prose: `task checks:live-leg` joins
`flake/live-leg.nix` against `inventory.toml` and reports every host as measured
or unproven — a host with no recorded measurement reads unproven, never passing.
MagicDNS is off on this tailnet, so `ssh lumi` does not resolve — lumi is
`100.110.93.14`; frieren resolves by name.

## Three verbs over one table

`taskfiles/checks.yml` is the inventory of gates: one row per `checks:*` task and
its kind — `leaf` (no input), `host` (one host), `cache` (asks a substituter).
The command, description and summary stay in the taskfile; the table owns only
the kind, which is the fact a taskfile cannot express.

```bash
task check:list KIND=host        # the table, with each task's live description
task check:leaf NAME=checks:prose
task check:host HOST=aristotle   # NAME= selects another host gate
task check:cache HOST=aristotle  # NAME= selects another cache gate
```

`check:verify` runs in `checks:quick`'s deps: a `checks:*` task with no row, or a
row naming no task, is exit 1 — so a new gate is a row, and a rename cannot leave
the table pointing at nothing. The named `checks:*` tasks remain the
implementation and stay invocable; the verbs are the uniform entry.

**Preserved hosts are a warning, not a check.** `status = "preserved"` is dormant, and
some are known-broken (cassini's `homeDirectory` conflict predates this tree).
`warm-host.sh --check`, `checks:build:route`, `infra:deploy:host:<host>` and `infra:apply:host:<host>` exit 0 before evaluating; revive one with `ALLOW_PRESERVED=1` only when the user names it.

**Never run `nix flake check` on a small host.** It evaluates every output in one
process: 339.78 s / 6078.5 MiB, SIGKILL on the 11 GiB NAS. `checks:flake` refuses
below 16 GiB; use `checks:host`/`checks:hosts` under `scripts/task/oom-guard.sh`.

## Nix linting & formatting

`checks:nix:lint` is read-only and fails on deadnix, reports statix. `checks:nix:fix`
writes; `checks:nix:format` is `alejandra --check`. All three run
`scripts/task/nix-fmt.sh --tools …`, resolving versions from the `flake.lock` pin.

### experimental-features global wiring

Enable `nix-command` / `flakes` / `pipe-operators` in `modules/global/global.nix` under `nix.settings` — NOT the flake `nixConfig` block (that is for substituters/trusted keys only; `experimental-features` is a daemon-level setting). Validate after editing with `nix-instantiate --parse modules/global/global.nix` (0.03 s, syntax) and then `task checks:host HOST=<a host on that chain>` (module system + every assertion, ~13 s / 720 MiB). Do **not** validate with `nix eval .#nixosConfigurations.<host>.config.networking.hostName`: it forces one option and type-checks nothing else (EXP-114).

Pitfall: `nix.settings` uses shallow attrset merge (`//`), so a host-level `experimental-features = [...]` **replaces** the global list entirely. The legacy `extra-experimental-features` key is a separate attrset entry that appends — both can coexist on the same host. Check hosts that override `experimental-features` (e.g. `testvm`) after changing the global default.

## Scripted checks are verdicts, not pipelines

The `scripts/task/*.sh` checkers use `set -uo pipefail` and **not** `-e` on
purpose: they gather several facts and map them to an exit-code table (0 ok,
1 drift, 2 cannot tell), so aborting on the first non-zero `dig`/`curl`/`nix
eval` would turn a verdict into a shell failure. Thirteen scripts do this; the
sweep and the guard additionally have to survive a child dying. Do not "fix" the
missing `-e` — `checks.<system>.scripts-shellcheck` (`shellcheck -S warning`, at
zero findings since 2026-10-27) is the gate for real defects in that class.

## Status

`checks:status` is the one check that proves nothing: it prints the task list and
`git status`. Use it to orient, never as evidence a change works.

Truth: `taskfiles/checks.yml`, `scripts/task/` — the gates and their scripts; this page is the routing.
