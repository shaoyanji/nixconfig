# A2A coding-handoff worker

A small A2A v1.0 peer that takes one kind of task, a coding handoff, and starts a coding agent for it. It is not a Hermes gateway: Hermes has no per-peer toolsets, so a peer that reaches it gets the full agent. Operator steps, upstream findings, probe scorecard and the vera and clanker design are in `docs/ops/a2a-workers.md`. The worker is a deterministic stdlib Python server, `scripts/a2a-worker/a2a_worker.py`, with no LLM turn in the request path.

## Contract

- `GET /.well-known/agent-card.json` (alias `agent.json`) and `GET /health` are public. The card advertises one skill, `coding-handoff`.
- `POST /` is JSON-RPC with a bearer token from `A2A_WORKER_TOKENS` (`name:token,...`, compared in constant time). Methods: `SendMessage` and `message/send`, `GetTask` and `tasks/get`. Anything else is method-not-found. `A2A-Version` must be `1.0` or `1.0.0` when sent. Bodies are capped at 64 KiB.
- The envelope is a JSON object or `key: value` lines with `subject` (`<repo>:<id>`), `repo` (a name from `A2A_WORKER_REPOS`, never a path), `base` (a ref name), `lane` (`^[a-z0-9-]{1,32}$`) and a brief carrying a REQUIREMENTS LOCK block.
- An accepted task returns a `task` with state working and an artifact `subject=<s> xs=xs:<s> branch=<b> worktree=<w> state=working` once the agent is started. A refused envelope returns a failed task that says why, as does a failed launch (the worktree and branch are removed and the subject can be retried). The same subject again returns the same ack, also after a restart (`subjects.json` in the state dir); during the launch the repeat gets state submitted. Launches in one lane run one after the other.

## What runs

Only `git worktree add -b a2a/<lane>/<slug>` in an allowlisted repo, `launch.sh` and the xs poster, each started with an argv list from values that passed a pattern. The brief goes to a 0600 file with control characters stripped, and the pane gets one bracketed-paste line that tells the agent to read that file. No endpoint of the worker runs a caller's command, and nothing uses a shell string. The agent that reads the brief does run commands, though (see below). `launch.sh` opens window `<slug>` in session `a2a-<lane>` with `env AGENT_SESSION=<lane>` and `freebuff --trust-agents --cwd <worktree>`.

Security boundary: the worker process is narrow, the product is not. A token holder gets agent-level execution as the worker user, because the brief is executed by an agent started with `--trust-agents`. The bearer token is a shell-equivalent credential on the worker host. Details and mitigations: `docs/ops/a2a-workers.md`, section Security boundary.

The worker's own environment holds the bearer tokens and `AGENT_TURNS_TOKEN`; its children get `AGENT_TURNS_TOKEN` and no bearer token. The coding agent runs as the worker's user with that user's credentials. It holds no fleet sops key, and the xs token can only post turns. The result comes back as an xs turn through `report.sh`, not through A2A.

## Install

Nix hosts: `programs.a2a-worker` in `modules/user/ai/a2a-worker.nix` (default off, enabled on no host). Set `environmentFile` to a string that starts with `/` or the systemd `%h/` specifier, such as `"/home/user/.config/a2a-worker/worker.env"` or `"%h/.config/a2a-worker/worker.env"` (a Nix path literal like `./worker.env` would copy the tokens into the store, so the module asserts against values that start with neither `/` nor `%h/`, and against `/nix/store` values) and list `repos`. State dir and repo paths are written to `ReadWritePaths` with a `-` prefix so a missing worktree does not stop the unit.

Hoody is not flake-managed: run `scripts/a2a-worker/install.sh` there as root. It installs under `/opt/a2a-worker`, creates user `a2a` and a unit bound to the tailnet address `100.103.100.122`, and ships an env template with no values. Unverified: that hoody runs systemd, that `freebuff` is installed for user `a2a`, and that the Hoody firewall passes tailnet traffic to port 9900.

## Check

`checks:a2a-worker:test` runs the worker against a temp repo with stub tmux. `agents:a2a:probe` scores a live worker, and the fixture runs the probe against the test worker.

Probe limit: with `--handoff` and a `probe_repo`, the probe sends a valid envelope twice and requires the same working task both times. It cannot see from outside whether a second agent started; the fixture checks that against a real worktree.
