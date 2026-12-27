# A2A coding-handoff worker

A small A2A v1.0 peer that takes one kind of task, a coding handoff, and starts a coding agent for it. It is not a Hermes gateway: Hermes has no per-peer toolsets, so a peer that reaches it gets the full agent. Operator steps, upstream findings, probe scorecard and the vera and clanker design are in `docs/ops/a2a-workers.md`. The worker is a deterministic stdlib Python server, `scripts/a2a-worker/a2a_worker.py`, with no LLM turn in the request path.

## Contract

- `GET /.well-known/agent-card.json` (alias `agent.json`) and `GET /health` are public. The card advertises one skill, `coding-handoff`.
- `POST /` is JSON-RPC with a bearer token from `A2A_WORKER_TOKENS` (`name:token,...`, compared in constant time). Methods: `SendMessage` and `message/send`, `GetTask` and `tasks/get`. Anything else is method-not-found. `A2A-Version` must be `1.0` or `1.0.0` when sent. Bodies are capped at 64 KiB.
- The envelope is a JSON object or `key: value` lines with `subject` (`<repo>:<id>`), `repo` (a name from `A2A_WORKER_REPOS`, never a path), `base` (a ref name), `lane` (`^[a-z0-9-]{1,32}$`) and a brief carrying a REQUIREMENTS LOCK block.
- An accepted task returns at once a `task` with state working and an artifact `subject=<s> xs=xs:<s> branch=<b> worktree=<w>`. A refused envelope returns a failed task that says why. The same subject again returns the same ack, also after a restart (`subjects.json` in the state dir).

## What runs

Only `git worktree add -b a2a/<lane>/<slug>` in an allowlisted repo, `launch.sh` and the xs poster, each started with an argv list from values that passed a pattern. The brief goes to a file and is pasted into tmux through a named buffer. No endpoint runs a caller's command, and nothing uses a shell string. `launch.sh` opens window `<slug>` in session `a2a-<lane>` with `env AGENT_SESSION=<lane>` and `freebuff --trust-agents --cwd <worktree>`.

The worker's own environment holds the bearer tokens and `AGENT_TURNS_TOKEN`; its children get `AGENT_TURNS_TOKEN` and no bearer token. The coding agent runs as the worker's user with that user's credentials. It holds no fleet sops key, and the xs token can only post turns. The result comes back as an xs turn through `report.sh`, not through A2A.

## Install

Nix hosts: `programs.a2a-worker` in `modules/user/ai/a2a-worker.nix` (default off, enabled on no host). Set `environmentFile` to a file outside the store and list `repos`.

Hoody is not flake-managed: run `scripts/a2a-worker/install.sh` there as root. It installs under `/opt/a2a-worker`, creates user `a2a` and a unit bound to the tailnet address `100.103.100.122`, and ships an env template with no values. Unverified: that hoody runs systemd, that `freebuff` is installed for user `a2a`, and that the Hoody firewall passes tailnet traffic to port 9900.

## Check

`checks:a2a-worker:test` runs the worker against a temp repo with stub tmux. `agents:a2a:probe` scores a live worker, and the fixture runs the probe against the test worker.

Probe limit: the probe's dedupe brief carries no REQUIREMENTS LOCK, so a live worker refuses it with a failed task that still names `xs:<subject>`. The probe compares those links, which proves a stable link and not a second launch. The fixture covers the launch dedupe.
