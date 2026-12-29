# nixconfig

![nixconfig: an elven mage contemplating a constellation of machines built from one flake](https://res.cloudinary.com/de1eajx01/image/upload/f_auto,q_auto,w_1200/assets/repos/nixconfig-v2)

[![nixcachix](https://github.com/shaoyanji/nixconfig/actions/workflows/nixcachix.yml/badge.svg?branch=main)](https://github.com/shaoyanji/nixconfig/actions/workflows/nixcachix.yml)
[![pages](https://github.com/shaoyanji/nixconfig/actions/workflows/pages.yml/badge.svg?branch=main)](https://github.com/shaoyanji/nixconfig/actions/workflows/pages.yml)
[![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**A personal knowledge civilization, compiled.** One flake describes the fleet
— a NAS, a netbook, a phone, an Oracle free-tier outpost — and every fact about
them lives as data a machine can answer, because an operator's memory is the
least reliable database in the fleet.

Multi-host Nix flake for NixOS, nix-darwin, Home Manager, and WSL-style container hosts.

## The thesis

Deterministic queries beat both recall and inference. The repo compiles its own
description — inventory, module graph, decision log, knowledge graph — so a
question like *"what touches this host"* is `task ops:kg:host HOST=eisen`, not a
grep and not a guess. Agents that work in this tree consume the compiled
surfaces first; a model is invoked only for the residue no deterministic plane
can answer.

```nix
inventory.toml ──► inventory.hosts        # hardware, network, status
AGENTS.nix     ──► agentsNotes            # decisions and proposals as data
.agents/skills ──► agentSkills            # procedures, one line each
docs + modules ──► knowledgeGraph         # what touches what
flake/policies ──► checks                # executable policy gates
```

## Start here

| Read | Why it's the interesting one |
| :--- | :--- |
| [`flake/policies.nix`](flake/policies.nix) | Every policy names its rule and its executable proof — a comment census [[flake/policies.nix#nix-comments-are-pointers]] and a prose budget [[flake/policies.nix#agent-prose-budget]] where growth is a decision with a diff |
| [`lib/knowledge-graph.nix`](lib/knowledge-graph.nix) | A graph database compiled in Nix; `checks:kg` has caught real regressions a typecheck couldn't |
| [`modules/services/llm-decision-router/`](modules/services/llm-decision-router) | A Go router that classifies provider vs. request errors — a malformed request never silently falls through to a weaker model |
| [`modules/services/fleet-sentinel.nix`](modules/services/fleet-sentinel.nix) | The closed loop: a ledger, a health gate, and a runbook, because a green socket is not a finished job |
| [`inventory.toml`](inventory.toml) | The single source the whole fleet projects from |

Live render: **[shaoyanji.github.io/nixconfig](https://shaoyanji.github.io/nixconfig)** —
the compiled documentation site, rebuilt on pushes to `main`.

Case studies: [`docs/case-studies.md`](docs/case-studies.md) — three incidents the
architecture caught, told at commit resolution.

## Layout

- `flake/*`: flake outputs and wiring.
- `hosts/*`: host entrypoints plus local identity, storage, and networking.
- `modules/profiles/*` and `modules/services/*`: canonical reusable host and service logic.
- `modules/user/*`, `modules/roles/*`, and `modules/shell/*`: user and role commitments.
- `docs/*`: operator and architecture references.

## Quick start

1. **Prerequisites**: NixOS or macOS with Nix (flakes and pipe operators enabled), [Task](https://taskfile.dev/installation/), and access to the private `modules/secrets` Git submodule.
2. **Clone repo**: `git clone --recurse-submodules https://github.com/shaoyanji/nixconfig.git && cd nixconfig`. In an existing checkout, run `git submodule update --init --recursive`.
3. **List tasks**: `task --list-all`, or browse them interactively with `task menu` if Gum is installed.
4. **Build without activating**: `task infra:plan:host:frieren`.
5. **Deploy from cache** (fleet operators only): make the closure available in the LAN cache first (for example, `task infra:warm:host:frieren` on its builder). Then `task infra:deploy:host:frieren` checks cache availability, activates the already-built closure, and checks the target's systemd state. It does not run the plan or build the closure.

## Module chains

The chains themselves (`globalModulesNixos`, `globalModulesImpermanence`,
`globalModulesContainers`, `globalModulesMacos`,
`globalModulesHome`, `globalModulesDemo`) are defined in
[`flake/module-sets.nix`](flake/module-sets.nix) and tabulated — with the hosts
that use each — in `docs/generated/fleet-module-chains.md` (`task docs:build`). That
table is canonical, so it is not duplicated here; which host runs which chain is
`nix eval --json '.?submodules=1#inventory.hosts'` (`software.module_chain`), not a list in a
second place.

**A module is imported by name, not by path.** `flake/nix-registry.nix` exposes
every file under `modules/` as `.#modules`, so `modules/profiles/base-node.nix`
is `self.modules."profiles.base-node"` — a chain, a host file and another module
all name it that way, and following an import no longer depends on which
directory the importer sits in. A relative path survives only where the import
is a load with arguments (a `callPackage` builder, the `global/user.nix`
constant). `checks.<system>.nix-registry` fails on a duplicate name or on a name
that resolves to no file, and `task ops:kg:module PATH=<file>` answers who
imports it.

`base-node.nix` (profile) provides the common NixOS baseline: kernel packages, SSH, keyd, NetworkManager, console, SOPS settings, user `devji`, common dev packages, and boot loader defaults (systemd-boot + EFI). Hosts import the profile directly or through `desktop-client.nix`; the `containers` and `nixos` features supply SOPS support.
`base-node.nix` also imports `modules/profiles/firewall-baseline.nix`, which enables the firewall and only opens TCP/22 by default. Hosts should add service/interface-specific allowances explicitly.

## Host lifecycle

Commissioning and decommissioning a host, the nixos-hardware profile check and the Disko
install from a NixOS ISO are in [`docs/host-lifecycle.md`](docs/host-lifecycle.md). Task entry points:
`task lifecycle:commission:new-host:<name>`, `task lifecycle:decommission:audit:<name>`,
`task lifecycle:decommission:clean:<name>`; CI warm-up is `ci = true` in `inventory.toml`
(`task dev:ci:plan`).

## Supported hosts

The fleet roster — 41 registered hosts across NixOS, nix-darwin, standalone Home Manager,
external non-Nix nodes, preserved and WIP machines — is defined once in
[`inventory.toml`](inventory.toml), the machine-readable source of truth, and
rendered by `lib/docs.nix`. Run `task docs:build` to print the store path
(see [`docs/fleet-inventory.md`](docs/fleet-inventory.md)).

`deckstation` is preserved, not actively deployed. Its configuration uses the
`containers` feature and sets up a Steam kiosk with greetd, tuigreet, gamescope
and Sunshine.

Per-host quirks and exceptions: `.agents/deploy/hosts/*.md`

## Pinning and updates

`nixpkgs` and all inputs are pinned via `flake.lock`. Update intentionally with lockfile bumps (for example `nix flake update` or targeted input updates), then review and commit `flake.lock` with the corresponding config changes. Note that a root `nix flake update` only advances the root inputs — branch-following transitive pins (e.g. `impermanence/nixpkgs`, `dms/dank-qml-common`) can stay stale for months. Run `task dev:flake:update-transitive` (or check first with `task checks:flake:transitive`) to catch those.

## Flake outputs

`nixosConfigurations`, `darwinConfigurations`, `homeConfigurations`, `legacyPackages`,
`checks` and `devShells`, assembled from [`flake/outputs.nix`](flake/outputs.nix)
via [`lib/mk-nixos-host.nix`](lib/mk-nixos-host.nix). The full assembly diagram and
how inventory entries project into each output live in
[`flake/outputs.nix`](flake/outputs.nix) and `AGENTS.md` § Architecture.

## Secrets & SSH CA

Secrets use `sops-nix`. The encrypted files, their recipient sets and the rekey procedure are
[`docs/sops-rekey.md`](docs/sops-rekey.md), which is canonical. The daily `rotate-ssh-cert`
flow, new server/workstation provisioning and TOTP with cloak are in
[`docs/ssh-ca.md`](docs/ssh-ca.md).

## Other configuration notes

- The NAS client recovery profile now lives in `modules/profiles/nas-client.nix`, which automounts `/Volumes/data` from the NAS host (`frieren`, previously `thinsandy`) for non-NAS hosts so the compatibility path stays available without relying on `hosts/common/localmounts.nix`.
- Agent tooling is present in the current tree: Hermes and ZeroClaw are configured in Nix, and the xs ledger is exposed through `task agents:xs:*`. See [`AGENTS.md`](AGENTS.md) for the current entry points.
- The experimental devcontainer configuration was reverted; there is no current repo-provided devcontainer image, so use the Taskfiles, flake outputs, and hosted workflows directly.

## Documentation

### Quick reference
- `AGENTS.md` - Agent routing helpers and task namespace summary
- `inventory.toml` - Canonical fleet inventory
- `docs/fleet-inventory.md`, `docs/modules-registry.md` - pointer pages; the generated
  catalog + knob registry are built with `nix build --no-link --print-out-paths '.?submodules=1#artifacts.docs'` (a store path, never committed)
- `lib/aki-site.nix` - the rendered site (`nix build '.?submodules=1#sites.fleet-docs-site'`; `task docs:site`)
- `docs/task-control-plane.md` - Task namespace policy and workflow examples
- `docs/frieren-access.md` - frieren service-access runbook (LAN/tailnet matrix, DNS, direct ports)
- `taskfiles/README.md` - Taskfile ownership map and shard reference
- `docs/host-lifecycle.md` - Commission and decommission runbook
- `docs/ssh-ca.md` - SSH CA workflow and TOTP with cloak

### Deployment
- `.agents/deploy/README.md` - Deploy routing and guardrails
- `.agents/deploy/hosts/*.md` - Per-host deployment exceptions
- `hosts/sledgehammer/USB.md` - Sledgehammer live USB creation guide

### Development
- `docs/generated/fleet-matrix.md` - Compact fleet context matrix for LLMs (built by `task docs:build`, never committed)
- `docs/userland-package-ownership.md` - Package ownership and role wiring

### Historical
- `AGENTS.nix` - Decisions, open work, handoffs and experiments as notes (`task ops:notes`)

### Site management
Manage site targets with `task dev:site:list`; build/preview/deploy the default target with `task dev:site:build`, `task dev:site:preview`, and `task dev:site:deploy`.
