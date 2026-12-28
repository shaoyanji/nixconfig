#!/usr/bin/env bash
# agents-tmux.sh — agent lane status by name, not index.
#
# `tmux capture-pane -t 0:3.1` breaks the moment a lane opens or closes; the
# lanes already carry names — in `pane_title` (`~> hermes`) for titled panes,
# in `window_name` otherwise. This resolves either to a pane_id once and
# captures that: `list` is the pane map, `show` the tail.
#
# xs remains the verified record (`task agents:xs:list`) — this is the live
# view: a pane that printed nothing proves nothing, a logged turn does.
# SESSION=<name> narrows to one session; a name that exists in several sessions
# is refused until SESSION says which. Test: tests/agents-tmux/run.sh.
# Task: agents:tmux, agents:tmux:show.
set -euo pipefail

die() { printf 'agents-tmux: %s\n' "$*" >&2; exit 2; }
command -v tmux >/dev/null || die "tmux is not on PATH"

# A cron or tool shell inherits no TMUX_TMPDIR, and without it tmux looks in
# /tmp/tmux-<uid> and reports "no tmux server" while the session is alive. The
# default is the caller's own runtime dir, never a fixed uid.
export TMUX_TMPDIR="${TMUX_TMPDIR:-/run/user/$(id -u)}"

# This reads the LOCAL tmux server, so it only tells the truth on the host the
# roster names (`[panes] host` in inventory.toml, the same declaration
# pane-watch.sh guards on). Elsewhere it would show an unrelated server.
ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
roster_host=$(awk '
  /^\[panes\]/{f=1; next} /^\[/{f=0}
  f && /^host[[:space:]]*=/{v=$3; gsub(/"/, "", v); print v; exit}' "$ROOT/inventory.toml" 2>/dev/null || true)
me=$(hostname -s 2>/dev/null || hostname 2>/dev/null || true)
if [ -n "$roster_host" ] && [ "$roster_host" != "$me" ]; then
  die "the roster [panes] belongs to ${roster_host}, this is ${me:-unknown}: run it there"
fi

# Optional SESSION= narrows list/show to one tmux session; unset means all.
SESSION="${SESSION:-}"

# Every pane of every session, one row each:
#   session|window_index|pane_index|pane_id|window_name|command|pane_title
panes() {
  tmux list-panes -a -F \
    '#{session_name}|#{window_index}|#{pane_index}|#{pane_id}|#{window_name}|#{pane_current_command}|#{pane_title}' \
    2>/dev/null |
    awk -F'|' -v s="$SESSION" 's == "" || $1 == s'
}

# name → `session:pane_id` lines, pane_title (with or without the `~>` prefix the
# panes here carry) first, then window_name. Several lines means the name is
# ambiguous across sessions, and the caller must say which with SESSION=.
resolve() {
  panes | awk -F'|' -v n="$1" '
    $7 == "~> " n || $7 == n {t[$1] = t[$1] == "" ? $4 : t[$1]}
    $5 == n {w[$1] = w[$1] == "" ? $4 : w[$1]}
    END {
      for (k in t) print k ":" t[k]
      if (length(t) == 0) for (k in w) print k ":" w[k]
    }' | sort
}

case "${1:-list}" in
  list)
    if ! tmux list-sessions >/dev/null 2>&1; then
      echo "agents-tmux: no tmux server"
      exit 0
    fi
    rows=$(panes)
    [ -n "$rows" ] || { echo "agents-tmux: no panes${SESSION:+ in session $SESSION}"; exit 0; }
    awk -F'|' '{printf "%s:%s.%s  %s  %s  %s  \"%s\"\n", $1, $2, $3, $4, $5, $6, $7}' <<<"$rows"
    ;;
  show)
    [ -n "${2:-}" ] || die "usage: agents-tmux.sh show <name> [lines]  (SESSION=<session> to pick one)"
    name="$2"
    lines="${3:-40}"
    case "$lines" in '' | *[!0-9]*) lines=40 ;; esac
    tmux list-sessions >/dev/null 2>&1 || { echo "agents-tmux: no tmux server"; exit 0; }
    matches=$(resolve "$name")
    [ -n "$matches" ] || die "no pane named or titled '$name'${SESSION:+ in session $SESSION} (try: agents-tmux.sh list)"
    if [ "$(wc -l <<<"$matches")" -gt 1 ]; then
      die "'$name' matches several sessions ($(tr '\n' ' ' <<<"$matches")): set SESSION=<session>"
    fi
    target=${matches#*:}
    . "$(dirname "${BASH_SOURCE[0]}")/lib/pane-redact.sh"
    pane_redact_init
    tmux capture-pane -p -S "-${lines}" -t "$target" | pane_redact
    ;;
  remain-on-exit)
    session="${2:-agents}"
    tmux has-session -t "=$session" 2>/dev/null || die "no tmux session '$session'"
    tmux set-option -t "=$session" remain-on-exit on
    printf 'agents-tmux: remain-on-exit on for %s\n' "$session"
    ;;
  *) die "usage: agents-tmux.sh [list | show <name> [lines] | remain-on-exit [session]]" ;;
esac
