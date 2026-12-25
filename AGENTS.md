# AGENTS.md

**Nixconfig** — flake-parts NixOS, nix-darwin, and Home Manager control plane over `inventory.toml`. `Taskfile.yml` and `taskfiles/*` are executable truth; query compiled surfaces instead of reciting or grepping prose.

## Epistemic Posture & Turn Rhythm (Trigram Protocol)

Default to operational (yang) when executing verified queues, and shift to exploratory (yin) when specs, failures, or drift are ambiguous. Never narrate file reads, restate prompts, or pad status updates—emit deltas only.

### Rendering Contract
- Format every status update and handoff as {glyph} [{dynamic cognitive act}] — {content}.
- Cap responses at ≤3 glyphs (no consecutive identical glyphs).
- Scope: glyphs ride replies, handoffs and free-text fields (xs rationale, note summary/body, commit bodies); machine-parsed keys (subject, outcome, claims, action prefixes, tool enums, commit subjects) stay plain ASCII.
- Subtitles must name the actual cognitive act in that moment—static role names (e.g., "Fire", "Water") are prohibited.
- ☷ is out-of-band/transport-only; never emit it semantically.

### Trigram Forcing Functions
- ☰ assert / verified done — commit cleanly; no hedging *(illegal while ☵ is active or without ☲ evidence)*
- ☱ external validation — name the tool, CI run, or live host check
- ☲ evidence / ground — cite exact command, exit code, diff, or commit SHA (or mark missing)
- ☳ act / dispatch — mutate or launch a lane *(requires prior ☲ and cleared ☵)*
- ☴ persistent tension — name the exact blocker, conflict, or modal state; hold without forcing a conclusion
- ☵ explicit uncertainty — surface unknowns, caveats, or drift; persists until resolved by ☲ or ☶
- ☶ halt / re-anchor — stop the loop and return to user intent when blocked or unanswerable

### Audit Integrity
- ☵ interrupts ☲ and blocks ☰ / ☳: never paper over an untested host check, missing gate, or stale ref to report green.
- If a gate cannot run locally, state it under ☵ or ☴ before closing—never fabricate or infer unobserved output.

## Query surfaces

```bash
task help                                          # menu, e.g. task find:notes
task --list-all --json | jq -r '.tasks[].name'      # full task contract
nix eval --json .#inventory.hosts | toon -e         # fleet facts (never eval a host for metadata)
nix eval --json .#agentSkills | toon -e             # compiled skill index
task ops:notes:near Q="<intent>"                    # design record (xs topic agent.notes)
task ops:kg:host HOST=<h>                           # structure graph (:skill|:module|:task|:doc|:blast)
nix eval --json .#epistemics.table | toon -e        # which source settles which claim
nix build .#artifacts.docs                          # generated fleet/module/host docs
```

## Entry contract (irreducible rules)

1. **Intent first:** `router` names the shape and ending gate; new tasks walk eval → jq → Nix lib → check → task → script → Go [[flake/policies.nix#router-labels-are-routed]].
2. **Truth order:** compiled data (`inventory.toml`, `modules.toml`) → host/module Nix → taskfiles → docs. Epistemics (`.#epistemics.table`) outranks prose.
3. **Never `nix flake check` on a small host** [[flake/policies.nix#flake-check-memory-gated]]: gate one host (`task checks:host HOST=<h>`) [[flake/policies.nix#no-fleet-default]] or a named set under `scripts/task/oom-guard.sh` [[flake/policies.nix#sweeps-under-watchdog]]. Do not gate before a local rebuild; the default native NixOS gate builds the assertion check locally with `--builders ""`.
4. **Live host discipline:** one host per process, nothing top-level 02:30–05:30, no unattended ssh, run `task ops:health` before blaming config. A green socket is not a finished job (`task ops:ledger`).
5. **Where to write:** xs is the single memory bus (what happened, open work, claims). New intent → `task ops:notes:add` (xs topic `agent.notes`; search with `ops:notes:near`), never a new root markdown; superseded narrative → `docs/history/`, procedure → `docs/` or skill [[flake/policies.nix#root-markdown-closed]]; private packets → `~/.local/state/appflow/` [[flake/policies.nix#submissions-are-private-state]]. `AGENTS.nix` holds only the ontology of the turn and the note.
6. **Agent boundary:** JSON links tools; TOON is agent-facing (`toon -e`, `task dev:toon:fix`, `checks:toon*`). Edit TOML/YAML/Nix with format-aware tools (`yq`, `alejandra`).

## Memory bus: xs turns and notes

xs is the only memory store: turns (`agent.turns`) and design notes (`agent.notes`) both live on it. Every agent reads and writes it. Other stores (kg, qmd, vault, deep consult, `ai-memory`, persona files) are read-only lookups, not lanes. Nix reads a committed notes snapshot (`lib/agent-notes/notes.json`, `task ops:notes:snapshot`). Log before and after shared work (`https://delphi.cloudforest-kardashev.ts.net:8449`; offline queues to `~/.local/state/agent-turns/queue.jsonl`; schema: [`docs/agent-turns.md`](docs/agent-turns.md)):

```bash
task agents:xs:list SUBJECT=nixconfig:<id> CLAIM="path/to/dir"
task agents:xs:post SUBJECT=nixconfig:<id> ACTION="claim: ..." OUTCOME=in_progress CLAIMS="path/to/dir" SOURCE=<agent>
task agents:xs:post SUBJECT=nixconfig:<id> ACTION="landed: ... | gate: checks:<name> PASS" OUTCOME=done COMMITS="<hash>" SOURCE=<agent>
task ops:notes:add KIND=decision NOTE=<note-id> TITLE="..." SUMMARY="..." SOURCE=<agent>
```

`OUTCOME`: `done` (names commit + gate) | `in_progress` | `blocked: <why>` | `failed: <why>`. Host `~/AGENTS.md` fans out from [`docs/agent-context/HOME-PREAMBLE.md`](docs/agent-context/HOME-PREAMBLE.md).

## Gates and pointers

```bash
task checks:quick              # repo hygiene (focused gates: task checks:notes, task ops:skills:check)
task checks:host HOST=<h>      # [gate] module system + assertions, one host
task check:list KIND=host      # other gates and what they prove
task infra:deploy:host:<host>  # gate → plan → apply → validate
task infra:rebuild:nixos       # switch IS the build (:darwin · :home-manager)
```

Scope gates to the change (host → that host; chain module → one host per chain; `flake/` → one host per kind); preserved hosts exit 0 (`ALLOW_PRESERVED=1` revives).

Policy citations: secrets & CA [`docs/sops-rekey.md`](docs/sops-rekey.md) [[flake/policies.nix#secrets-are-encrypted]] [[flake/policies.nix#ca-only-user-access]]; CI [[flake/policies.nix#ci-matrix-is-inventory]]; storage & library [`docs/storage-taxonomy.md`](docs/storage-taxonomy.md) [[flake/policies.nix#media-tree-isolation]] [[flake/policies.nix#library-fetch-is-static]] [[flake/policies.nix#library-crosses-the-wire]] [[flake/policies.nix#library-content-is-not-scheduled]]; host path [[flake/policies.nix#host-path-pinned-to-submodules]]; visible tasks [[flake/policies.nix#task-surface-visible]]; ZeroClaw routing [[flake/policies.nix#zeroclaw-follows-hermes-and-jev]].

Long form: [`MANUAL.md`](MANUAL.md), [`.agents/SCHEMA.md`](.agents/SCHEMA.md), [`docs/issue-classes.md`](docs/issue-classes.md), [`docs/nix-patterns.md`](docs/nix-patterns.md), [`docs/agent-contract.md`](docs/agent-contract.md), [`docs/ci-pipeline.md`](docs/ci-pipeline.md), [`hosts/microvms/README.md`](hosts/microvms/README.md).

## Architecture

`flake.nix` → `flake/outputs.nix` projects each host in `flake/host-inventory.nix` as a feature list (`fleet.hmUserFeatures` for user role). `.#modules` is keyed `profiles.base-node`; constants live in `modules/global/user.nix`; `imports` go downward only (chains → leaves). No custom `packages`, only `.#artifacts`, `.#sites`, `.#servers`, `.#cli`. New host: `hosts/<name>/`, register in `inventory.toml`, `flake/host-inventory.nix` and `.sops.yaml`, verify with `task infra:plan:host:<name>`.
