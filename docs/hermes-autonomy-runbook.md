# Hermes autonomy runbook

What stops an agent from waking, powering off or deploying a machine, how the
operator pauses Hermes cron jobs, and how to find out who woke eisen.

Trigger: unauthorized night wakes of the gaming PC `eisen`. The operator wakes,
powers and deploys. An agent that needs one of those stops and asks.

## Architecture: three barriers

1. **Default deny for agents, allow for a person at a terminal.**
   `scripts/task/lib/agent-gate.sh` is the first cmd of each gated task. It
   refuses (exit 4) when stdin is not a TTY, when neither stdout nor stderr is
   one, when `HERMES_SUPERVISED_CHILD` or `AGENT_SESSION` is set, or inside
   quiet hours. `AGENT_SESSION=<lane>` is the pane marker: `panes-rebuild.sh`,
   `freebuff-headless`, `freebuff-remote` and `agy-subagent` export it, so an
   agent in a tmux pane (which has a pty) is refused too. A person typing in an
   agent pane's own shell inherits it and is refused: use a separate shell. The
   refusal reads: `STOP. This is a power/deploy action and agents may not run
   it. Ask the operator to run: <command>`.
   Policy: [[flake/policies.nix#side-effect-tasks-source-the-gate]]. Fixture:
   `task checks:agent-gate:test`.
2. **Quiet hours 02:30-05:30 local.** The gate also refuses a person during
   these hours so a late-night command is a deliberate act. The operator
   overrides the clock only, with `AGENT_GATE_QUIET_OK=1 task <name>`. The
   override does not clear the TTY or the agent marker.
3. **Hermes deny globs.** `approvals.deny` in
   `modules/user/ai/hermes-persona/config.yaml` blocks the wake, power, deploy
   and rebuild command prefixes in agent turns. `scripts/task/hermes-check.sh`
   asserts every rule and one live `hermes approvals test` verdict.

Exempt on purpose: the `qmd-eisen-embed-sync` systemd timer on frieren
(02:00 on the 1st of the month, `hosts/frieren/infra-stack.nix`). It runs the
script directly and never goes through `task`. It is the only legitimate
scheduled wake. The script gates itself (an inlined copy of the check, since the
store build cannot source the lib), and the unit sets
`Environment=AGENT_GATE_UNIT=qmd-eisen-embed-sync`, honored only while
`AGENT_SESSION` and `HERMES_SUPERVISED_CHILD` are unset. Honest limit: an agent
could set that variable itself, so `approvals.deny` carries `*AGENT_GATE_UNIT=*`.
`deploy-netbook.sh` and `instabox.sh suspend` gate themselves with the lib, so a
direct `bash scripts/task/...` call is covered. `instabox.sh wake` stays open
because the unattended delphi agent cascade wakes the clanker box with it.

Not covered by any script guard: a same-user raw magic-packet sender
(`wakeonlan`, `etherwake`, a python UDP socket) needs no script. Only the deny
globs and keeping those tools off the host stop it.

Agents are also never told how to wake eisen: skills, the persona and task
scripts do not name the wake task ([[flake/policies.nix#agents-never-told-to-wake]]).
Taskfiles and docs may, because a person reads them.

### Gated tasks

`infra:wol:eisen`, `infra:wol:host:eisen`, `infra:deploy:host:netbook`,
`infra:apply:host:netbook`, `infra:apply:fleet`, `dev:qmd:sync:eisen` (not for
`--dry-run`, `--check`, `--status`, `--help`), `burgernas:wol`,
`burgernas:poweroff`, `instabox:suspend`, `instabox:wake`.

### Known gaps

- `infra:rebuild:*`, `infra:deploy:host:*` and `infra:apply:host:*` (the
  wildcards, one task per prefix, not one per host) are not gated, on purpose.
  `task infra:job:start RUN=<task>` runs a task through `scripts/task/job.sh`,
  whose runner pipes stdout and stderr into `tee`, so the gate would read the
  operator's own detached deploy as an agent and refuse it. No workflow, systemd
  unit or script calls them non-interactively (only `services:deploy:host:*`,
  `infra:deploy:menu` and `infra:job:start`, all operator-started). The deny
  globs `task infra:deploy*` and `task infra:apply*` are their only barrier, and
  they are prefix matches (next item).
- The gated list is fixed in `flake/policies.nix` (`gatedTasks`). A new power
  or deploy task is not covered until it is added there and to its taskfile.
- The `approvals.deny` globs are prefix matches. `command_allowlist` still
  approves `shell command via -c/-lc flag`, so `bash -c 'task infra:wol:eisen'`
  can evade a glob. The agent gate catches that case through the TTY and
  `HERMES_SUPERVISED_CHILD`. Whether Hermes matches the allowlist entries as
  patterns is not verified here, so the allowlist was left alone.
- `HERMES_SUPERVISED_CHILD=1` is exported by the gateway unit
  (`modules/user/ai/hermes-user.nix`), so it marks gateway, cron and A2A
  spawned tool shells. An agent run from a person's own terminal (a pi or
  Claude Code session on a TTY, without the marker) is not distinguished from
  that person. Only the deny globs and the persona rules apply there.

## A2A: can a peer message reach tool execution?

Read from commits `e0dfa622` and `ac5aaa06` and from the persona config:

- `gateway.platforms.a2a` is enabled on port 9900, and `profiles.hermes.a2a`
  mounts it on the tailnet (port 8475) for frieren and delphi.
- The inbound platform toolset is `platform_toolsets.a2a: [hermes-cli, a2a]`.
  `hermes-cli` is the same toolset the CLI session uses, so an accepted peer
  message runs as a full agent turn with terminal access. Authentication is the
  bearer pair token `A2A_PEER_TOKEN`; a peer holding it is trusted.
- The commits say "No host applied". Check `hermes gateway status` on each host
  before assuming it is live.

Finding: a peer message can reach tool execution. It runs inside the gateway
unit, so it inherits `HERMES_SUPERVISED_CHILD` and meets the agent gate and the
deny globs. The persona rule is that a peer message never authorizes a power,
wake, deploy or push action. Not verified: how Hermes scopes the `a2a` toolset
at runtime. The A2A config was not changed.

## Inspect and pause Hermes cron jobs

Run these as the operator on the host that runs the gateway (`~/.hermes` is
imperative state and is not in this repo).

```bash
hermes cron list                # not referenced in the repo; confirm with `hermes cron --help`
hermes cron pause <id>          # not referenced in the repo; confirm with `hermes cron --help`
hermes cron resume <id>         # referenced in scripts/task/hermes-check.sh
hermes cron incidents           # open incidents
hermes cron cancel <job id>     # frees a run that holds the job's single slot
```

`list` and `pause` are the obvious counterparts of `resume`. The repo does not
reference them, so check the flags before relying on them.

Which jobs matter here: `pane-idle-watch` (the pane steward) and any steward
cron. Outside the operator's active hours they may only post a proposal turn
(`task agents:xs:post OUTCOME=blocked: awaiting operator`), never execute.

**Trip warning.** `scripts/task/hermes-check.sh` counts a paused job as bad
(`paused job(s): ... resume: hermes cron resume <id>`), so a deliberate pause
makes `task checks:hermes` fail. The check was not changed. The owner decides
whether it should tolerate a deliberate pause (for example a marker file or a
name list) or whether pausing should stay loud.

## Who woke eisen?

Typical commands to adapt. They are not verified in this repo.

On eisen, for the boot time and the reason:

```bash
last -x | head -20
journalctl --list-boots | tail -5
journalctl -b -1 -n 50 --no-pager          # the previous boot's last lines
journalctl -b 0 -n 80 --no-pager           # the current boot's first lines
journalctl -k -b 0 | grep -i 'wake\|PME\|magic'
```

On frieren or delphi (any host that can send a packet), around the wake time:

```bash
journalctl --since '<YYYY-MM-DD HH:MM>' --until '<YYYY-MM-DD HH:MM>' --no-pager \
  | grep -i -E 'wol|wakeonlan|infra:wol|qmd-eisen'
systemctl list-timers --all | grep -i qmd-eisen
```

Hermes traces (imperative, not in the repo):

```bash
grep -rn 'infra:wol' ~/.hermes/
```

The xs turn log:

```bash
task agents:xs:list Q="wol"
```

Reading the result: a wake at 02:00 to 02:10 on the 1st that ends in a poweroff
is the monthly timer. Anything else is not. A gate refusal leaves no packet; a
packet from before this change cannot be attributed from the repo alone.

## Operator actions

- Wake eisen: `task infra:wol:eisen`, then `task infra:wol:eisen:online`.
- At night: `AGENT_GATE_QUIET_OK=1 task infra:wol:eisen`.
- Monthly sync by hand: `task dev:qmd:sync:eisen` (dry run: add `-- --dry-run`).
