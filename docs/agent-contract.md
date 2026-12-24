# Agent contract: exit predicates and evidence

Routing lives in `AGENTS.md` and the `task-plane` skill. This page defines the edge-caller split, playbook exit predicates, and required evidence object.

## Edge caller vs typed lookup

Call a known pattern directly (`task ops:kg:host HOST=fern` — 145 ms, exact). Use `task agents:call Q=` only when the phrasing is unknown; exit 2 names the Pareto quadrant (`needle3` | `decompose` | `reason`). For batch runs, use `task agents:call:batch`. The call surface is read-only single lookups (`ops:kg:*`, `ops:ask`, `ops:notes:show`, `ops:ledger`, `dev:closure:size`); `scripts/task/toolcall.sh --list-tools` prints it, and anything that builds, fans out, or needs a human choice stays off it. [[flake/policies.nix#edge-caller-before-reasoning]] [[flake/policies.nix#daemon-clears-kelly]]

There is no generic `nix:eval` task because a catch-all eval risks whole-toplevel forcing [[flake/policies.nix#flake-check-memory-gated]]. Evaluate the exact attribute needed.

## Playbook declaration & exit predicates

Emit one line before the first tool call: `ROUTE <PLAYBOOK> :: <goal> :: <hosts>` (`FEATURE`, `DEBLOAT`, `DESLOP`, `INVESTIGATE`, `FLEET`; unsure → `INVESTIGATE`).

- **FEATURE:** `task checks:host HOST=<h>` exits 0; option evaluates to intended value; build on a builder only if derivations were added; behavior exercised end-to-end.
- **DEBLOAT:** consumers proven absent via `task ops:kg:blast` / `nix why-depends`; `task dev:closure:diff` shows negative delta; `task checks:host HOST=<h>` green.
- **DESLOP:** diff touches comments/descriptions/dead code only; `checks:nix:format` + `checks:nix:lint` clean; `checks:host HOST=<h>` green before and after.
- **INVESTIGATE:** cites at least one graph path and one evaluated attribute; zero edits.
- **FLEET:** per-host exits run one host per process under watchdog [[flake/policies.nix#no-fleet-default]]; xs `done` frame records previous generation for rollback.

## Evidence object

Every completion claim carries one record per predicate:

```json
{"cmd": "task checks:host HOST=frieren", "exit": 0, "artifact": "/nix/store/…", "predicate": "assertions + module system"}
```

## Reviewer split

Needle 3 is a tool caller only (never classification — use rules or Jev → Laya → Julia-1, see `docs/mail-agent.md`). A writer is not a reviewer: the reviewer checks evidence, correctness risk, secret exposure, and worktree collisions, and returns PASS or FAIL without editing.
