---
name: vera-devtools
description: "Use when running an llm-agents.nix tool on vera."
version: 1.0.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['vera', 'llm-agents', 'rtk', 'fence', 'devtools', 'nix-run']
    related_skills: ['vera', 'nix-eval', 'task-plane']
---

# vera-devtools — the llm-agents.nix toolkit, on vera, from any host

Vera is the only host that may install or run these packages: delphi has 2 OCPU
and lumi 961 MiB. Every call is one `nix run` on vera, reached through the hop
`task vera:ssh` already owns. The flake is pinned to a rev — the pin is the
version.

## When to Use

- Output from a shell, test, git or build command is about to flood your context.
- You need to run generated or untrusted code where the network is closed.
- You want one of the other packages by name.
- A lane broke and you need to know whether it is vera's disk, the pin, or a kernel feature.

## The surface

```bash
task vera:dev:list                          # catalogue: cost and verdict per package
task vera:rtk -- git status                 # rtk proxies: git, test, err, json, deps, find, gh
task vera:fence -- -c 'cmd && cmd2'         # sandboxed, network blocked
task vera:dev TOOL=tuicr -- --help          # any package by name
task vera:dev:tty TOOL=tuicr                # same, with a terminal for a TUI
task vera:dev:doctor                        # disk, userns, nix, pin resolution
```

`rtk` is a set of proxies, not a filter you pipe into: `rtk test`, `rtk err
<cmd>`, `rtk json <file>`, `rtk ls`, `rtk deps`. Run the proxy instead of the
raw command — that is where the saving is.

## The two that earn their place

**rtk** compresses before the text reaches context. Measured on vera: `rtk err
false` returns one line, `[FAIL] Command failed (exit code: 1)`, and the
command's exit code still propagates through the task.

**fence** blocks all network access by default. Measured on vera: a `curl` inside
the sandbox dies `CONNECT tunnel failed, response 403` while `id -un` answers
`dev` and `/tmp` stays writable. It reads `fence.jsonc` from the cwd or a parent,
or a template via `-t` (`npm-install`, `ai-coding-agents`).

Then: **tuicr** is a diff-review TUI — a human's tool, not an agent's, and it
needs `vera:dev:tty`. Everything else in the catalogue is an overlap with a tool
the fleet already has (`qmd`, `agent-browser`, `.#knowledgeGraph`, kanban) or a
novelty; `vera:dev:list` says which, with the size.

## Rules that each cost a run

- **Never use the branch ref.** `github:numtide/llm-agents.nix` asks GitHub's API
  for the head on every run, and vera's shared IP is rate limited (403). The
  script pins `?rev=`; override with `LLM_AGENTS_REV` or `LLM_AGENTS_FLAKE`.
- **2048 MiB of disk, or exit 9.** Vera is 20 GiB. Every run carries the guard in
  its own remote command and names `task vera:gc` instead of failing a fetch
  halfway. `gno` unpacked 2.0 GiB and was the one failure of seventeen.
- **User namespaces are off by default.** Ubuntu 24.04 sets
  `kernel.apparmor_restrict_unprivileged_userns=1`, so bwrap dies
  `setting up uid map: Permission denied` before it can sandbox anything. The
  fence lane tests first and names the repair: `task vera:dev:userns on`. That
  sysctl is transient — a VPS reboot restores the stricter default, and
  `userns off` reverts it now.
- **fence prints one `Permission denied` line first.** At startup it reads vera's
  `.bashrc`, which sources `~/.nix-profile` — a path the sandbox denies. So every
  run shows `/home/dev/.bashrc: line 21: … Permission denied` before your own
  output. It is the sandbox working, not your command failing; `SHELL` and
  `BASH_ENV` do not move it, and plain argv commands print it too.
- **A TUI needs `-tt` on both hops.** `ssh -t` only allocates a terminal when
  stdin already is one, which is never true for a piped task; `vera:dev:tty`
  forces it at the lumi hop and at vera.
- **ccusage and agentsview stay where the logs are.** They parse the local CLI
  logs that produced the work, so vera has nothing for them to read, and shipping
  an agent's logs to a VPS carries whatever that agent read. Run them on the host
  that holds the logs.

Truth: `scripts/task/vera-dev.sh`, `taskfiles/vera.yml`, and the host facts in
the `vera` skill.