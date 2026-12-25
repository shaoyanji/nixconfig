# Host agent contract

> Prepended to `~/AGENTS.md` by `lib/home-agents.nix`. Repo root: `~/Documents/nixconfig` (`task` from `$HOME` forwards there).

## Nix ground rules

- **Pure flake eval:** untracked files are invisible to Nix (`git add` first); include `?submodules=1` when evaluating this repo.
- **Eval ≠ build ≠ switch:** `nix eval` checks options/assertions, `nix build` checks derivations, `task infra:rebuild:nixos` proves activation. Never claim one proves another.
- **No `nix flake check` or fleet-wide eval on small hosts** (6 GiB → SIGKILL). Gate one host (`task checks:host HOST=<h>`), warm heavy builds via CI/remote builder (`task checks:build:route`), and never edit `/nix/store` or hand-hack `~/.config` for Nix-managed files.
- **Query compiled surfaces, not prose:** `nix eval --json .#inventory.hosts.<host>`, `nix eval --json .#bagua.summary`, `nix eval --json .#epistemics.table`, `task ops:notes:near Q="..."` (`AGENTS.nix` is only the turn/note ontology).
- **Formatting & edits:** edit Nix/YAML/TOML with `alejandra`/`yq`; stage named paths only (never `git add -A`, `git commit -a`, or `git stash` in a shared checkout).

## Live-host & coordination rules

- **One `nixos-rebuild` at a time.** No unattended ssh (Tailscale browser checks hang). 02:30–05:30 on `frieren` is reserved for backups/upgrades.
- **Secrets:** `task infra:sops:get:*`; never print values. Run `task ops:health` before blaming config.

## Turn rhythm

- **Posture & glyphs:** `## Epistemic Posture & Turn Rhythm (Bagua Protocol v2.1)` in `~/Documents/nixconfig/AGENTS.md` is the copy; its data is `nix eval --json .#epistemics.posture | toon -e`. Render status as `{glyph} [{act}] — {delta}`, ≤3 glyphs per reply, no two adjacent alike; ☵ blocks ☰/☳ and a stale ref forces ☵ + ☱; ☷ is out-of-band/EOF only, never semantic.

## Memory

- **One lane: xs turns.** Read `task agents:xs:list LIVE=1` first; log before and after shared work with `task agents:xs:post`. The turn's `rationale` carries continuation, and the newest turn per subject decides what is live.
- **No other lane.** Design notes live on xs topic `agent.notes` (`task ops:notes:add`) and hold design intent, not event memory. kg, qmd, vault, deep consult, `ai-memory` and persona files are read-only lookups (`.#memoryLayers`). Never write `~/.hermes/handoff*.md` or `~/.agents/handoffs/*`.
