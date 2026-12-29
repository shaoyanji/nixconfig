#!/usr/bin/env bash
# cron-audit.sh — read-only audit of the Hermes cron surface.
#
# Answers four questions per job, the ones the phase 3B audit asks a person:
#   owner/delivery, stop condition, bounded output, and a failure signal.
# It prints what the files say and checks the two things a script can check:
# every live job has a delivery target and a prompt, and no incident is open.
#
# Usage:
#   bash scripts/task/cron-audit.sh          # report, exit 0
#   bash scripts/task/cron-audit.sh --check  # exit 1 on a defect, 2 if unreadable
#
# Exit: 0 clean · 1 defect named · 2 cannot tell (missing jq/sqlite3/ledger).
# Read-only: never creates, edits, pauses or runs a job. It only reads
# $HERMES_HOME/cron/jobs.json and executions.db.
set -uo pipefail

home="${HERMES_HOME:-$HOME/.hermes}"
jobs_file="$home/cron/jobs.json"
db="$home/cron/executions.db"
mode="report"

case "${1:-}" in
  "") ;;
  --check) mode="check" ;;
  -h | --help)
    sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  *)
    echo "usage: $0 [--check]" >&2
    exit 2
    ;;
esac

if ! command -v jq >/dev/null 2>&1; then
  echo "cron-audit: jq is not on PATH — cannot read jobs" >&2
  exit 2
fi

if [ ! -r "$jobs_file" ]; then
  echo "cron-audit: no $jobs_file — nothing scheduled on this host"
  exit 0
fi

defects=0
unknown=0

total="$(jq -r '(.jobs // []) | length' "$jobs_file" 2>/dev/null)"
case "$total" in
  '' | *[!0-9]*)
    echo "cron-audit: cannot parse $jobs_file" >&2
    exit 2
    ;;
esac

echo "== jobs ($total)"
# id, name, schedule, enabled/state, deliver, last status, streak
jq -r '(.jobs // [])[]
  | [ .id,
      (.name // "?"),
      (if .schedule.kind == "once" then "once" else (.schedule.expr // .schedule.display // "?") end),
      ((if .enabled == false then "false" else "true" end) + "/" + (.state // "?")),
      (.deliver // "none"),
      (.last_status // "never"),
      ((.failure_streak // 0) | tostring) ]
  | @tsv' "$jobs_file" 2>/dev/null |
  while IFS=$'\t' read -r id name sched live deliver last streak; do
    printf '  %-14s %-28s %-13s %-16s deliver=%-7s last=%-8s streak=%s\n' \
      "$id" "$name" "$sched" "$live" "$deliver" "$last" "$streak"
  done

# A live job must say where its output goes and what it should do.
while IFS=$'\t' read -r id name missing; do
  [ -n "$id" ] || continue
  echo "  FAIL $id ($name): missing $missing"
  defects=$((defects + 1))
done < <(jq -r '(.jobs // [])[]
  | select(.enabled != false)
  | [ .id, (.name // "?"),
      ( [ (if ((.prompt // "") | length) == 0 then "prompt" else empty end),
          (if ((.script // "") | length) == 0 and ((.prompt // "") | length) == 0 then "prompt-or-script" else empty end),
          (if ((.deliver // "") | length) == 0 then "deliver" else empty end) ]
        | unique | join(",") ) ]
  | select(.[2] != "")
  | @tsv' "$jobs_file" 2>/dev/null)

paused="$(jq -r '(.jobs // [])[]
  | select(.state == "paused" or (.enabled == false and (.state // "") != "completed"))
  | .id + "(" + (.name // "?") + ")"' "$jobs_file" 2>/dev/null)"
if [ -n "$paused" ]; then
  echo "  FAIL paused job(s): $(echo "$paused" | tr '\n' ' ')"
  defects=$((defects + 1))
else
  echo "  ok   no paused job"
fi

if ! command -v sqlite3 >/dev/null 2>&1 || [ ! -r "$db" ]; then
  echo "  SKIP ledger $db unreadable — incidents and run age unasserted"
  unknown=$((unknown + 1))
else
  open="$(sqlite3 -cmd '.timeout 3000' "$db" \
    "select count(*) from cron_incidents where state in ('detected','alerted');" 2>/dev/null)"
  case "$open" in
    '' | *[!0-9]*)
      echo "  SKIP could not read cron_incidents — incidents unasserted"
      unknown=$((unknown + 1))
      ;;
    0) echo "  ok   no open incident" ;;
    *)
      echo "  FAIL $open open incident(s):"
      sqlite3 -cmd '.timeout 3000' "$db" \
        "select id, job_id, failure_type, first_seen_at from cron_incidents
         where state in ('detected','alerted') order by last_seen_at desc limit 8;" 2>/dev/null |
        while IFS='|' read -r iid jid kind seen; do
          printf '         %-22s job=%s type=%s first=%s\n' "$iid" "$jid" "$kind" "$seen"
        done
      echo "         ack with: hermes cron incidents ack <incident-id>"
      defects=$((defects + 1))
      ;;
  esac

  long_run="$(sqlite3 -cmd '.timeout 3000' "$db" \
    "select substr(id,1,8) || ' ' || cast((julianday('now') - julianday(claimed_at)) * 86400 as int) || 's'
     from executions where status = 'running'
       and (julianday('now') - julianday(claimed_at)) * 86400 > 450
     order by claimed_at limit 3;" 2>/dev/null)"
  if [ -n "$long_run" ]; then
    echo "  FAIL run(s) past 450s (slot held): $(echo "$long_run" | tr '\n' ' ')"
    defects=$((defects + 1))
  else
    echo "  ok   no run older than 450s"
  fi
fi

echo "== verdict"
if [ "$defects" -gt 0 ]; then
  echo "  DEFECT: $defects"
  exit 1
fi
if [ "$unknown" -gt 0 ]; then
  echo "  CANNOT TELL: $unknown ledger read(s) skipped"
  [ "$mode" = "check" ] && exit 2
fi
echo "  clean: $total job(s), no open incident, no held slot"
exit 0
