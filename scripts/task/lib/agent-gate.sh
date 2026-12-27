#!/usr/bin/env bash
# agent-gate — refuse a power or deploy task to anything that is not a person at a terminal.
#
# Why (night wakes of eisen): the wake and power tasks of the fleet are plain
# commands, so a gateway turn, a cron prompt, an A2A-driven worker or a coding
# agent in a tmux pane could run them whenever a ledger row suggested it. Four
# independent signals say "agent", and any one of them refuses the task:
#   1. stdin is not a TTY, or neither stdout nor stderr is one (cron, systemd,
#      a gateway tool shell, a pipe);
#   2. HERMES_SUPERVISED_CHILD is set: the hermes gateway unit exports it, so every
#      tool shell a gateway, cron or A2A turn spawns inherits it, even under a pty;
#   3. AGENT_SESSION is set: every agent pane and headless agent wrapper exports
#      it (scripts/task/panes-rebuild.sh, freebuff-headless, freebuff-remote,
#      agy-subagent), and an agent's tool shell has a pty, so 1 alone misses it.
#      The marker is inherited, so a HUMAN typing in an agent pane's own shell is
#      refused too: open a separate shell for power tasks;
#   4. local time is inside the quiet hours 02:30-05:30.
# A person at a terminal clears 1, 2 and 3 by being one. Quiet hours (4) are the
# only one a person may override, with AGENT_GATE_QUIET_OK=1 in front of the command.
#
# The gate also lives in the scripts the gated tasks call, so `bash scripts/task/x.sh`
# does not walk around it: qmd-eisen-embed-sync.sh (an inlined copy of this check,
# because modules/scripts/qmd-eisen-embed-sync.nix readFile()s the script alone and
# a relative lib path does not exist in the store), deploy-netbook.sh and
# instabox.sh suspend.
#
# Unattended unit exemption: the monthly qmd-eisen-embed-sync systemd timer has no
# TTY and runs at 02:00, so it sets AGENT_GATE_UNIT=qmd-eisen-embed-sync in its
# unit Environment. agent_gate honors it ONLY when the caller passes that same
# unit name as its third argument (task-level gates pass none, so they never
# honor it) and ONLY when AGENT_SESSION and HERMES_SUPERVISED_CHILD are both
# unset. HONEST LIMIT: this is an environment variable, so an agent could set
# AGENT_GATE_UNIT itself. The hermes deny list therefore carries `*AGENT_GATE_UNIT=*`
# (modules/user/ai/hermes-persona/config.yaml approvals.deny). An agent that is
# not under hermes (a raw pane lane) is stopped only by AGENT_SESSION being set.
# Also honest: the guards live in scripts. Any same-user raw magic-packet sender
# or python UDP socket needs no script at all, and nothing here can stop that;
# only the hermes deny globs and the absence of the tools can.
# Policy: flake/policies.nix#side-effect-tasks-source-the-gate
# Runbook: docs/hermes-autonomy-runbook.md
#
# Usage in a taskfile (first cmd, so a refusal stops the task):
#   - bash scripts/task/lib/agent-gate.sh <task-name> "<exact human command>"
# Usage from bash:
#   . scripts/task/lib/agent-gate.sh; agent_gate <task-name> "<exact human command>"
#   agent_gate_is_agent && echo "an agent"
# A unit that is exempt passes its name: agent_gate <name> "<cmd>" <unit>
#
# Exit: 0 allowed, 4 refused. Pure bash, no dependencies.
#
# Test seams, honored ONLY when AGENT_GATE_TEST=1 (tests/agent-gate/run.sh):
#   AGENT_GATE_FORCE_TTY=1    treat the session as a terminal
#   AGENT_GATE_NOW_HHMM=0310  the clock, as HHMM

# 0 when the caller is an agent (or cannot be shown to be a person), 1 for a person.
agent_gate_is_agent() {
  [ -n "${HERMES_SUPERVISED_CHILD:-}" ] && return 0
  [ -n "${AGENT_SESSION:-}" ] && return 0
  if [ "${AGENT_GATE_TEST:-}" = "1" ] && [ "${AGENT_GATE_FORCE_TTY:-}" = "1" ]; then
    return 1
  fi
  [ -t 0 ] || return 0
  { [ -t 1 ] || [ -t 2 ]; } || return 0
  return 1
}

# 0 when local time is inside 02:30-05:30.
agent_gate_quiet_hours() {
  local hhmm="${AGENT_GATE_NOW_HHMM:-}"
  if [ "${AGENT_GATE_TEST:-}" != "1" ] || [ -z "$hhmm" ]; then
    hhmm="$(date +%H%M)"
  fi
  case "$hhmm" in
    [0-9][0-9][0-9][0-9]) ;;
    *) return 1 ;;
  esac
  local mins=$((10#${hhmm:0:2} * 60 + 10#${hhmm:2:2}))
  [ "$mins" -ge 150 ] && [ "$mins" -lt 330 ]
}

# agent_gate <task-name> <exact human command> [exempt-unit]
agent_gate() {
  local name="${1:-?}" cmd="${2:-task $1}" unit="${3:-}"
  if [ -n "$unit" ] && [ "${AGENT_GATE_UNIT:-}" = "$unit" ] &&
    [ -z "${AGENT_SESSION:-}" ] && [ -z "${HERMES_SUPERVISED_CHILD:-}" ]; then
    return 0
  fi
  if agent_gate_is_agent; then
    {
      echo "agent-gate: $name refused (no terminal, or HERMES_SUPERVISED_CHILD or AGENT_SESSION is set)."
      echo "STOP. This is a power/deploy action and agents may not run it. Ask the operator to run: $cmd"
    } >&2
    exit 4
  fi
  if agent_gate_quiet_hours && [ "${AGENT_GATE_QUIET_OK:-}" != "1" ]; then
    {
      echo "agent-gate: $name refused during quiet hours (02:30-05:30 local)."
      echo "STOP. This is a power/deploy action and agents may not run it. Ask the operator to run: $cmd"
      echo "  Operator at the keyboard: AGENT_GATE_QUIET_OK=1 $cmd"
    } >&2
    exit 4
  fi
  return 0
}

# Executed directly (taskfile cmd), not sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  [ $# -ge 1 ] || { echo "usage: agent-gate.sh <task-name> <human command>" >&2; exit 2; }
  agent_gate "$@"
fi
