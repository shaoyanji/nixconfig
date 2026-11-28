---
name: instabox
description: "Pick me to reach an InstaBox machine without their CLI, and to use clanker as the fleet's offload box: the API key in sops, API file upload/download, `exec` and detached jobs without ssh, plus Nix closure import for heavy work on lumi."
version: 0.3.0
author: Shaoyan Ji (shaoyanji), Buffy
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['instabox', 'vps', 'ssh', 'api', 'builder', 'agent-vm', 'offload']
    related_skills: ['codespace', 'infra', 'tmux', 'task-plane']
---

# instabox — machines over HTTP and plain ssh

| | |
| :--- | :--- |
| Surface | `task instabox:*` (`taskfiles/instabox.yml`) |
| Implementation | `scripts/task/instabox.sh` — `curl`, `jq`, `ssh` |
| Key | `INSTABOX.API.KEY` in `modules/secrets/apikeys.yaml` (`INSTABOX_API_KEY` overrides) |
| API | `https://api.instabox.sh`, header `X-API-Key: ibk_…` |
| `clanker` | `m_agq3fp4qk6ohhviucwvdizryk4` — 4 vCPU (EPYC), 8 GiB, 20 GiB on `/data`, user `user` with sudo + docker |

Nothing here installs the provider CLI. It is a Node/TypeScript program with a
login, a config directory and a wholesale dependency tree; every call this skill
makes is one HTTP request, and everything is already in the closure (`curl`,
`jq`, `openssh`) or in sops.

## The transports, narrowest first

1. **`exec` — one API call, no ssh.** `task instabox:exec -- clanker 'nproc'`.
   Returns stdout, stderr and the command's exit status; mints nothing and needs
   no `known_hosts`. This is the path for an unattended agent.
2. **`put` / `get-file` — one file over the API.** These use
   `PUT /v1/machines/<id>/files` and `GET .../files/content`. They carry raw
   bytes without ssh, and both sides write through a temporary name before the
   final rename. Use them for job scripts, tree archives, logs and results.
3. **`ssh` — a real shell.** `task instabox:ssh -- clanker`, or
   `task instabox:ssh -- clanker 'uname -a'`. Use it for an interactive session, a
   pty, or a port forward.
4. **`token` — print the ssh line** for a tool that cannot read sops. The line
   *is* the credential (see below), so treat it as a password.

## SSH without their CLI

Prefer the bootstrapped Cloudflare tunnel path. `ssh-setup clanker` writes a
cache-local ed25519 key, pins the machine host key fetched through the
authenticated API, and `ssh`/`run` automatically use that path when its
`<id>.cfssh.json` exists. Cloudflare is currently public key-only SSH at the
edge; it does not yet have a Cloudflare Access policy or an automated key
rotation lane. Treat interactive SSH as operator control, not the ZeroClaw
agent lane.

The gateway fallback mints a seven-day token whose username is the credential.
The script keeps that token inside a mode-0600 generated ssh config instead of
`<token>@host` argv. Before first use it scans the gateway host key and refuses
unless the key matches the API response's `hostKeyFingerprint`; after that it
uses `StrictHostKeyChecking=yes` with the cache known_hosts. Lumi cannot reach
the gateway keyscan path at present, so the fallback fails closed here rather
than weakening verification.

`token` still prints the raw ssh line for tools that cannot read sops. Treat
that output as a password. `DELETE /v1/machines/<id>/ssh-tokens` revokes every
token of the machine at once.

## Traps that cost a run

- **`name` is for people, `m_…` is for the API.** Every path takes the id; the
  script resolves a name by listing the workspace, so a renamed machine is one
  wrong answer, not a silent create.
- **The run clock is a hard stop.** `autoSuspendAfterSeconds` is 1800 and
  `maxRunMinutes` 120 on this workspace: a build that outlives the window is
  suspended mid-flight. Check `instabox:get NAME | jq -r .state` before blaming
  the command, and keep long work restartable.
- **`wake` is not `resume`.** An auto-suspended machine wakes; a stopped one
  starts. A machine that answered 404 may simply be in another workspace — a key
  reaches only its own, and another workspace's machine is indistinguishable
  from a missing one.
- **Delete needs a confirmation header** on keys minted after the rollout
  (`409 delete_confirmation_required`). This skill never deletes.
- **Commands are one shell string** (`bash -lc`), so a quote-sensitive command
  belongs in a file on the machine, not inline.

## clanker as a job box (`task clanker:*`)

`clanker` is a permanent fleet fixture as of 2026-11-06 (plan:
`AGENTS.nix` note `clanker-offload-fixture`), driven by
`scripts/task/clanker.sh`. It is a 4 vCPU / 8 GiB Instabox VM, so it takes the
work that is measured in minutes and has a result to copy back — not state.

| What | How |
| :--- | :--- |
| One-time bring-up | `task clanker:up` — single-user Nix at `$HOME/.nix-profile`, `nix.conf` with the fleet substituters, `max-jobs = 4`, `cores = 1`, `sandbox = false` |
| The toolbox | `task clanker:profile` — sends the tree, builds `.#homeConfigurations.clanker` (`role:lean`: git, gh, go, go-task, ripgrep, jq, yq, tmux, direnv, rsync, shellcheck) and runs the generation's own `activate` |
| A closure build | `task clanker:nix -- 'hostChecks.x86_64-linux.fern' --wait` |
| A closure imported here | `task clanker:closure -- 'homeConfigurations.lumi.activationPackage'` — build remotely, stream `nix-store --export` back, import locally |
| A Go binary | `task clanker:go -- ./modules/services/turns-dashboard --wait` |
| Anything in the repo checkout | `task clanker:run -- '<cmd>'`, then `clanker:wait`, `clanker:logs`, `clanker:result` |
| A browser session | `task clanker:browser -- tests/clanker-browser/session.sh --wait` — `nix shell` enters the pinned numtide `agent-browser`, the ephemeral overlay container owns Chromium, `$CLANKER_OUT` comes back |
| Anything else | `task clanker:job -- '<cmd>'` — no tree upload |

**The job is a directory**, not a process: `/data/jobs/<id>/{cmd.sh,log,exit}`. The
wrapper writes `exit` last, so the *absence* of `exit` is what "running" means — a
pid file would go stale across the suspend the box does to itself. `setsid` starts
it, so closing the ssh channel does not kill it; the 120-minute run clock does, and
that is why long work is written to resume from its log.

**The tree travels from `HEAD`, including initialized submodule content**, so a
build uses the last commit, not what is in your working tree. Commit first, or
the box builds yesterday. The archive crosses through the InstaBox file API;
SSH is no longer on the job path.

**No credential goes there that can write to a cache.** Measured 2026-11-06: a
build on clanker warms nothing, because the box holds no cachix or R2 key, and a
result comes back only through `clanker:result` or `clanker:closure` (file API,
since the image has no rsync). Giving it one is a deliberate temporary exception, never a default.


## Lumi's Codespaces-shaped offload

Use clanker when a command is expected to compile, evaluate broadly, install a
large toolchain, drive a browser, or otherwise exceed lumi's 961 MiB RAM:

```bash
task clanker:run -- 'make heavy-target'
task clanker:devshell -- ./templates/agent-shell#default 'agent-browser --version'
task clanker:browser -- tests/clanker-browser/session.sh --wait
task clanker:closure -- 'homeConfigurations.lumi.activationPackage'
task clanker:nix -- 'hostChecks.x86_64-linux.fern' --wait
```

`devshell` is the interactive-environment analogue: the committed tree and the
flake shell cross to the box. `browser` is the browser analogue: one POSIX
shell script crosses with the job, `nix shell` enters the root flake's pinned
`github:numtide/llm-agents.nix/<locked-rev>#agent-browser`, and the entire open
→ act → inspect → capture → close session runs in the ephemeral overlay
container. Put artifacts in `$CLANKER_OUT`; after `--wait` they are under
`.clanker-out/<job>/out`. Because the container exits at the end, Chromium and
its crashpad/helper processes do not leak into clanker's host environment.
`closure` is the Nix handoff: clanker compiles or substitutes the closure, then
lumi imports the finished store paths. A local activation can still create tiny
profile/generation symlinks, but it must not compile the substantial closure.
SSH gateway failure does not block these paths; only `clanker:ssh` and
`clanker:forward` still need SSH.

Watch both disks, not just `/data`: the original single-user Nix store is `/nix`
on the small root filesystem, while jobs and home live on `/data`. Nix builds
and devshells run in a pinned Alpine container whose only special capability is
`SYS_ADMIN` for one overlay mount: clanker's `/nix` is the read-only lower,
`/data/nix-overlay/upper` receives every new store path and SQLite copy-up, and
the job's `/tmp` and `/build` are also on `/data`. The container is not a trust
boundary beyond docker itself — docker access is already root-equivalent on this
offload box — but it is the storage boundary that keeps the 16 GiB root disk
from filling. Measured 2026-11-28: the lumi Home Manager activation closure
built through this path, root stayed at 901 MiB free, `/data/nix-overlay` grew
to about 2.0 GiB, and lumi imported the six generation paths it was missing.
The browser shell is the capacity ceiling, not a failure: the pinned
`agent-browser` closure carries Chromium and its media stack. Once warm it
occupies about 2.5 GiB in `/data/nix-overlay`; after the measured browser
proof `/data` had about 1.8 GiB free while root still had about 900 MiB free.
A cold browser run therefore needs several GiB of `/data` slack, while a warm
re-run is small. The Nix task paths refuse to start when `/data` has under
1 GiB free (`CLANKER_MIN_FREE_KB` overrides), but that floor is not a sizing
proof for a cold closure. `task clanker:clean-overlay -- --yes` is the
explicit cache reset and forces the next browser run to download its closure
again. `task clanker:status` prints both filesystems. Do not delete
`/data/nixroot`, `/data/nix-offload`, `/data/nix-overlay`, job directories,
swapfiles or the Nix store as an improvised fix.

## What is on the box

Measured 2026-11-06 on `clanker`, after `clanker:up` + `clanker:profile`: Ubuntu,
4 vCPU / 8 GiB, home `$HOME=/data/home` (on the `/data` disk — activation refuses
any other `homeDirectory`), single-user Nix at `/data/home/.nix-profile` with a
3.3 GiB store, and the lean profile's `gh`, `go`, `go-task`, `jq`, `yq`, `tmux`,
`ripgrep`, `rsync`, `direnv`. **`rsync` exists only through the profile** — the
image itself ships docker, go, node and python3 but no rsync and no nix.

Truth: `taskfiles/instabox.yml`, `scripts/task/instabox.sh` — the executable contract; this page is the procedure.
