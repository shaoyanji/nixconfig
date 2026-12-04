# Host agent contract

> Prepended to each host card by `lib/home-agents.nix` (`task dev:inventory:home-agents`).

## Where you are

- Repo root: `~/Documents/nixconfig` (`task` from `$HOME` forwards there).
- Full routing/gates: `AGENTS.md`; doc/skill contract: `.agents/SCHEMA.md`; service map: `MANUAL.md`.
- Query compiled facts, never prose: `nix eval --json .#inventory.hosts.<host>`, `task ops:notes:near Q="..."` (never read `AGENTS.nix` in full), `task ops:kg:host HOST=<host>`.

## Live-host rules (non-negotiable)

- **No top-level `nix eval` or `nix flake check`** on small hosts (6 GiB → SIGKILL). Gate one host (`task checks:host HOST=<h>`).
- **Eval ≠ build ≠ runtime.** Never claim one proves another.
- **No unattended ssh** (Tailscale browser checks hang). One `nixos-rebuild` at a time.
- **02:30–05:30 window on frieren** is reserved for backups/upgrades.
- **Do not build on constrained targets** — warm via CI/remote builder (`task checks:build:route`).
- **Secrets:** `task infra:sops:get:*`; never print values.

## Orchestration lane (hermes and stewards)

1. **Route, do not execute.** Builds, uploads, pushes, email, and edits belong to worker panes. Queue if busy.
2. **Never interrupt a pane.** No `Escape`/`Ctrl+C`; inspect with `task agents:tmux:show NAME=<lane>`, send long text via `load-buffer` + `paste-buffer` + `Enter`. Recovery: `agent-pane-session-recovery`.
3. **No handoff files.** Never author/read `~/.hermes/handoff*.md` or `~/.agents/handoffs/*`; use xs turns or `AGENTS.nix`.
4. **Routing:** one `jev-decide classify --provider typesafe --text-file - --criteria .agents/skills/router/assets/labels.json --min-probability 0.8 --min-margin 0.15` per turn (0 selected, 2 needs_review, 1 error → fallback table with `jev_called: false`).

## Agent turns (xs) & shared checkout discipline

Log before (`OUTCOME=in_progress` with `CLAIMS=`) and after (`OUTCOME=done` with `COMMITS=` + passing gate) via `task agents:xs:list` / `task agents:xs:post` (see `AGENTS.md`).

- Stage named paths only — never `git add -A`, `git commit -a`, or `git stash` in a shared checkout. Sustained work uses `git worktree add`.
- Run `task ops:health` and `task ops:ledger:toon` before blaming config; a green socket is not a successful job.

## Memory order (authority: `.#memoryLayers`)

1. `task agents:xs:list` (coordination) → 2. `task ops:notes:near` (design record) → 3. `task ops:kg` / `qmd` (structure/prose) → 4. Obsidian vault (personal prose, never repo facts) → 5. mem0/supermemory (advisory) → 6. `ai-memory` (scratch only).
