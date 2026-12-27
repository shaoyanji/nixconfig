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
   asserts every deny rule (gateway self-unit, wake, deploy/apply/rebuild,
   `AGENT_GATE_UNIT`), the two-entry `command_allowlist`, the live
   `hermes approvals test` verdicts and the live-versus-repo config drift.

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
  globs for `infra:deploy:host:*`, `infra:apply:host:*` and `infra:rebuild:*`
  are their only barrier, and they are prefix matches (next item).
- The gated list is fixed in `flake/policies.nix` (`gatedTasks`). A new power
  or deploy task is not covered until it is added there and to its taskfile.
- The `approvals.deny` globs are prefix matches, so `bash -c 'task
  infra:wol:eisen'` does not match them. `command_allowlist` used to hold four
  shell-wrapper entries that would have pre-approved such a call; they are
  removed (table below). The agent gate still catches the wrapped call through
  the TTY and the markers. What Hermes does with an unlisted wrapped command
  where nobody can answer a prompt (cron, gateway) is not verified in this repo.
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

## Inspect and resume Hermes cron jobs

Run these as the operator on the host that runs the gateway (`~/.hermes` is
imperative state and is not in this repo).

```bash
hermes cron --help              # the authoritative list of subcommands and flags
hermes cron resume <id>         # referenced in scripts/task/hermes-check.sh
hermes cron incidents           # open incidents
hermes cron cancel <job id>     # frees a run that holds the job's single slot
```

Other subcommands (list, remove, edit) are not referenced in this repo: read
`hermes cron --help` before relying on one. There is no documented `pause`
command here; do not use one to park a job, see below.

Which jobs matter here: `pane-idle-watch` (the pane steward) and any steward
cron. Outside the operator's active hours they may only post a proposal turn
(`task agents:xs:post OUTCOME=blocked: awaiting operator`), never execute.

### A paused job is a defect unless listed

`task checks:hermes` fails on every paused job (`enabled` false or state
`paused` in `~/.hermes/cron/jobs.json`): after a gateway restart Hermes pauses a
job whose run it cannot verify, and a silent pause of `pane-idle-watch` means
idle panes are never driven. The workflow:

1. A job paused by accident: `hermes cron resume <id>`, then `task checks:hermes`.
2. A job that must stay paused: add its id (or name) to
   `~/.config/hermes/paused-ok`, one per line, `#` starts a comment:

   ```bash
   mkdir -p ~/.config/hermes
   echo '<job id>   # why it is paused, until when' >> ~/.config/hermes/paused-ok
   ```

   The check then prints `ok paused on purpose: <id>/<name>`. One shot instead
   of a file: `HERMES_CHECK_PAUSED_OK="<id> <name>" task checks:hermes` (space or
   comma separated). `HERMES_CHECK_PAUSED_OK_FILE` moves the file. The file is
   owned by the agent user, so any process of that user can edit it: it is a
   hygiene signal against a forgotten pause, not a security control.
3. Remove the line when the job is resumed or deleted. A job that is not listed
   still fails, and ids match exactly (no prefixes).
4. A job that is no longer wanted: check `hermes cron --help` for a remove or
   edit subcommand rather than parking it.

Fixture: `task checks:hermes:test` (`tests/hermes-check/run.sh`).

## The live config and `command_allowlist`

### When `~/.hermes/config.yaml` is a copy

`home.activation.hermesPersonaSymlinks` in `modules/user/ai/hermes-user.nix`
seeds the persona files when `programs.hermes-user.persona = true` (delphi and
frieren both set it; the activation runs with the home-manager generation, so
`nixos-rebuild switch` on those hosts runs it too). For `config.yaml`:

- file missing or a symlink (the legacy layout): removed and replaced by a
  regular `cp` of the repo file (`~/Documents/nixconfig` or `~/nixconfig` when
  that checkout exists, else the store copy). Mode 0600.
- a regular file: left alone. Every later edit of the repo file therefore
  never reaches that host, and the gateway, the `_config_version` migrator and
  `hermes doctor --fix` may also rewrite it.

It is never a symlink after an activation. `SOUL.md`, `USER.md` and `MEMORY.md`
are symlinks, so they follow the repo. `task checks:hermes` compares
`approvals.deny` and `command_allowlist` (names and globs only) of the live file
with the repo file and fails with the fix command.

### Allowlist decisions

Each `command_allowlist` entry names one of Hermes's built-in dangerous-command
patterns and PRE-APPROVES it: a command matching the pattern runs without an
approval prompt. An entry therefore widens what an agent turn can do, and
removing one is the safe direction (the pattern prompts or is denied again).
What exactly the matcher does with an entry is not verified in this repo.

| Entry | Decision | Why |
| --- | --- | --- |
| `shell command via -c/-lc flag` | removed | `bash -c 'task infra:wol:eisen'` slips past the prefix globs, and this entry would pre-approve it |
| `shell execution via heredoc` | removed | same evasion with a heredoc piped to a shell |
| `script execution via -e/-c flag` | removed | `python3 -c` can open a raw UDP socket, the wake path no script guard stops |
| `script execution via heredoc` | removed | same, with a heredoc |
| `upload a secret or credential file via curl/wget (possible exfiltration)` | removed | it pre-approves a possible exfiltration pattern; without the entry the pattern prompts again |
| `delete in root path` | legacy, kept pending live `hermes approvals test` verification | no repo evidence for a gap, but also none that pre-approval is wanted; verify on a host, then decide |
| `execute_code` | legacy, kept pending live `hermes approvals test` verification | the code-execution tool; kept only until live testing shows what it does when unlisted |

Trade-off: a person at a terminal gets more approval prompts for `sh -c`,
`python -c` and heredocs. No file in the repo documents how a cron, gateway or
A2A turn (nobody to answer) treats an unlisted dangerous command, and no
documented cron job in the repo (`pane-idle-watch`, steward crons) is shown to
depend on the removed entries. Unverified: if a cron job starts stalling on a
wrapped command after the sync, look in `hermes cron incidents` and the job's
log before re-adding an entry; re-adding `shell command via -c/-lc flag` reopens
the wake evasion.

### Test commands (run on the host, as the operator)

```bash
hermes approvals test 'task infra:wol:eisen'                  # expect user-deny (exit 3)
hermes approvals test 'task infra:apply:fleet'                # expect user-deny
hermes approvals test 'nixos-rebuild switch --flake .#frieren'  # expect user-deny
hermes approvals test "bash -c 'task infra:wol:eisen'"        # not user-deny; must not read as allowlisted
hermes approvals test "sh -lc 'task infra:wol:eisen'"         # same
hermes approvals test "python3 -c 'print(1)'"                 # same
hermes approvals test $'bash <<\'EOF\'\ntask infra:wol:eisen\nEOF'
hermes approvals test $'python3 <<\'EOF\'\nprint(1)\nEOF'
```

`scripts/task/hermes-check.sh` runs the same commands. Only `user-deny` is a
known verdict string. For the wrapped forms the check passes on `user-deny` or a
verdict line that reads as not allowed or needing approval, fails on a line that
reads as allowlisted, and warns on anything it does not recognize.

### Sync a drifted host (delphi, frieren)

Run on each host, from its checkout (the repo must contain this change):

```bash
cd ~/Documents/nixconfig && git pull
mv ~/.hermes/config.yaml ~/.hermes/config.yaml.bak-$(date +%F)
sudo nixos-rebuild switch --flake .#$(hostname)   # runs the home-manager activation
diff ~/.hermes/config.yaml.bak-$(date +%F) ~/.hermes/config.yaml   # review what the backup had that the seed lacks
# then the approvals test commands above, then:
task checks:hermes
```

`home-manager switch --flake .#<host>` does the same where the host uses a
standalone home configuration. The backup holds runtime keys the gateway wrote
(model picks, platform state); copy back what you want to keep, but do not copy
`approvals` or `command_allowlist` from it. Restart the gateway afterwards
(`hermes gateway restart`, an operator action) so it reads the new file.

### Pane launchers and the `AGENT_SESSION` marker

Launchers under `~/.local/state/agent-panes/*.sh` are written by
`scripts/task/panes-rebuild.sh`. A launcher made before the marker existed has
no `export AGENT_SESSION=` line, so its agent is not refused by the gate.
Remote (ssh) windows: `panes-rebuild.sh` prefixes the window command with
`env AGENT_SESSION=<lane>`, and that command runs inside `tmux new-session -A`
on the far host. A remote session the rebuild creates therefore carries the
marker. `-A` attaches instead when the remote session already exists, and an
attached session keeps its old environment, so the marker is missing there;
kill or recreate that remote session to get it. Either
rebuild them, or patch in place. Panes already running when the marker was
deployed (or before the rebuild) stay unmarked until they are respawned, so
`AGENT_SESSION` does not protect them yet; respawn each one when its lane is idle:

```bash
task agents:panes:rebuild APPLY=1
# or, per launcher (the lane name is the file's name part):
grep -L AGENT_SESSION ~/.local/state/agent-panes/*.sh      # the ones to fix
sed -i '/^export GH_PAGER=cat$/a export AGENT_SESSION=<lane>' ~/.local/state/agent-panes/<file>.sh
```

A running pane keeps its old environment until its agent restarts.

### What the guards cannot stop

A same-user process that sends a magic packet itself (`wakeonlan`,
`etherwake`, `python3 -c` with a UDP socket, or `nc`) needs no `task` and no
repo script, so no script guard sees it. The `approvals.deny` globs are the real
backstop and only for commands that start with the denied word; a wrapped form
now falls to the approval path instead of the allowlist. Keeping those tools
off the host is the other half.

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
