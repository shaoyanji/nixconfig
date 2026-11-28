#!/usr/bin/env bash
# Terminate one clanker job without treating the existence of an exit file as a
# substitute for process death.
set -u

id="${1:-}"
jobs="${2:-/data/jobs}"
status="${3:-/data/job-status}"
case "$id" in
  ''|*[!A-Za-z0-9-]*) echo "clanker-cancel: bad job id" >&2; exit 2 ;;
esac

sdir="$status/$id"
if [ -f "$sdir/exit" ] || { [ ! -f "$sdir/authoritative" ] && [ -f "$jobs/$id/exit" ]; }; then
  echo "already exited: $id"
  exit 0
fi

mkdir -p "$sdir"
pattern="$jobs/$id/wrap[.]sh"
pids="$(pgrep -f "$pattern" 2>/dev/null || true)"

if [ -n "$pids" ]; then
  first_pid="${pids%%[[:space:]]*}"
  pgid="$(ps -o pgid= -p "$first_pid" 2>/dev/null | tr -d ' ' || true)"
  case "$pgid" in
    ''|*[!0-9]*) pgid="$first_pid" ;;
  esac

  group_alive() {
    ps -eo pgid= 2>/dev/null | awk -v pgid="$pgid" '$1 == pgid { found = 1 } END { exit found ? 0 : 1 }'
  }

  kill -TERM "-$pgid" 2>/dev/null || {
    for pid in $pids; do
      kill -TERM "$pid" 2>/dev/null || true
    done
  }

  n=0
  while group_alive && [ "$n" -lt 12 ]; do
    sleep 0.5
    n=$((n + 1))
  done

  if group_alive; then
    kill -KILL "-$pgid" 2>/dev/null || {
      for pid in $pids; do
        kill -KILL "$pid" 2>/dev/null || true
      done
    }
    n=0
    while group_alive && [ "$n" -lt 6 ]; do
      sleep 0.5
      n=$((n + 1))
    done
  fi

  if group_alive; then
    echo "clanker-cancel: process group $pgid survived SIGKILL; not writing exit state" >&2
    exit 1
  fi
fi

n=0
while [ ! -f "$sdir/exit" ] && [ "$n" -lt 8 ]; do
  sleep 0.5
  n=$((n + 1))
done

if [ ! -f "$sdir/exit" ]; then
  printf '143\n' >"$sdir/exit.tmp"
  mv "$sdir/exit.tmp" "$sdir/exit"
fi

printf 'cancelled %s (exit %s)\n' "$id" "$(cat "$sdir/exit")"
