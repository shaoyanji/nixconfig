#!/usr/bin/env bash
# Start a coding agent for one A2A task in tmux and hand it the brief.
#
# Usage: launch.sh <lane> <window> <worktree> <brief-file>
#        launch.sh --deliver <target> <brief-file>     (internal, run detached)
# Called by a2a_worker.py with an argv list; every value is re-checked here and
# nothing from the brief is ever placed on a command line or in a shell string.
#
# One persistent tmux session `a2a-<lane>` per lane, one window per task, started
# with `env AGENT_SESSION=<lane>` (the pane marker, docs/hermes-autonomy-runbook.md).
# The agent is `freebuff --trust-agents --cwd <worktree>`; A2A_WORKER_AGENT_CMD
# replaces the command words (tests, other agents). The agent is told to read the
# 0600 brief file by one line sent as a bracketed paste (paste-buffer -p) and one
# Enter; the brief itself, with control characters already stripped by the
# worker, is never typed into the pane. A fresh TUI needs time to draw its prompt,
# so delivery runs detached and this script returns at once. Delivery output,
# including any failure, is appended to deliver.log in the worker state dir (the
# parent of the briefs dir).
#   A2A_WORKER_BOOT_WAIT      seconds to let a new pane settle before pasting (default 8)
#   A2A_WORKER_DELIVER_DETACH 0 delivers inline (tests)
# Exit: 0 started · 2 bad input · 1 tmux failure
set -uo pipefail

die() { printf 'launch: %s\n' "$*" >&2; exit "${2:-2}"; }

deliver() { # deliver <target> <brief-file>
  local target=$1 brief=$2 wait=${A2A_WORKER_BOOT_WAIT:-8} buf step
  step() { "$@" || { printf '%s deliver %s: %s failed\n' "$(date -u +%FT%TZ)" "$target" "$2" >&2; return 1; }; }
  case $wait in '' | *[!0-9]*) wait=8 ;; esac
  [ "$wait" -eq 0 ] || sleep "$wait"
  buf="a2a-$$"
  step tmux set-buffer -b "$buf" -- "Read the task brief in $brief and carry it out exactly. Work only in this worktree." || return 1
  step tmux paste-buffer -p -b "$buf" -d -t "$target" || return 1
  step tmux send-keys -t "$target" Enter || return 1
}

if [ "${1:-}" = --deliver ]; then
  [ $# -eq 3 ] || die "usage: launch.sh --deliver <target> <brief-file>"
  deliver "$2" "$3"
  exit $?
fi

[ $# -eq 4 ] || die "usage: launch.sh <lane> <window> <worktree> <brief-file>"
lane=$1 win=$2 wt=$3 brief=$4
[[ $lane =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "bad lane"
[[ $win =~ ^[a-z0-9][a-z0-9-]{0,95}$ ]] || die "bad window name"
[[ $wt =~ ^/[A-Za-z0-9._/-]+$ ]] && [ -d "$wt" ] || die "worktree is not an existing absolute path"
[[ $brief =~ ^/[A-Za-z0-9._/-]+$ ]] && [ -f "$brief" ] || die "brief is not an existing absolute path"
command -v tmux >/dev/null || die "tmux is not on PATH" 1

session="a2a-$lane"
if [ -n "${A2A_WORKER_AGENT_CMD:-}" ]; then
  read -r -a agent <<<"$A2A_WORKER_AGENT_CMD"
else
  agent=(freebuff --trust-agents --cwd "$wt")
fi

if tmux has-session -t "=$session" 2>/dev/null; then
  tmux new-window -d -t "$session:" -n "$win" -c "$wt" env "AGENT_SESSION=$lane" "${agent[@]}" || die "tmux new-window failed" 1
else
  tmux new-session -d -s "$session" -n "$win" -c "$wt" env "AGENT_SESSION=$lane" "${agent[@]}" || die "tmux new-session failed" 1
fi

target="$session:$win"
logf="$(dirname "$(dirname "$brief")")/deliver.log"
if [ "${A2A_WORKER_DELIVER_DETACH:-1}" = 0 ]; then
  deliver "$target" "$brief" >>"$logf" 2>&1
else
  setsid -f bash "${BASH_SOURCE[0]}" --deliver "$target" "$brief" </dev/null >>"$logf" 2>&1
fi
printf 'launch: %s started\n' "$target"
