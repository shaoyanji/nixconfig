#!/usr/bin/env bash
# Close the abandoned half of a finished order.
#
# The ledger is append-only and stuck on: a lane that claims `in_progress` and
# never posts again keeps that claim live for STALE_DAYS (7), so every later
# steward reading `agents:xs:list` sees the same order still open and re-issues
# it. The dispatch did not fail — it completed under a newer subject and nobody
# closed the old one — so the fix is a `done` turn on the old subject, naming the
# evidence, not a shorter stale window (which would also hide a crashed lane).
#
# Selection is scripts/task/xs-reap-select.jq: an unresolved lane older than
# AGE_MIN whose OWNER has posted newer work on another subject. A silent owner
# is a crashed owner: the lane stays live on purpose.
#
# Read: the one read model (xs-turn-list.sh, FORMAT=json) — no second auth path, and
# deliberately NOT LIVE=1: the live queue is computed either way, while LIVE=1
# would narrow `turns` to unresolved entries and hide the very evidence (a later
# `done` by the same owner) this selector needs.
# Write: xs-turn-post.sh, attributed to the reaper with OUTCOME=done
# and the evidence in ACTION. Dry by default; APPLY=1 is the only mode that writes.
#
# Task: agents:xs:reap · protocol: docs/agent-turns.md · skill: xs-turns
# Exit: 0 nothing to reap, or every candidate reaped · 1 candidates found, dry run
#       wrote nothing · 2 no usable read or bad input · 3 a reap turn did not post
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
LIST=$ROOT/scripts/task/xs-turn-list.sh
POST=$ROOT/scripts/task/xs-turn-post.sh
SELECT=$ROOT/scripts/task/xs-reap-select.jq

age=${AGE_MIN:-90}
kinds=${KINDS:-in_progress}
apply=${APPLY:-}
# SOURCE is the reaper's own name here and the list script's endpoint FILTER
# there, so it must not survive into the read: the task passes SOURCE=xs-reap,
# and an inherited value would ask the endpoint for turns from a source that has
# never posted and report a clean sweep. Same for the other read filters.
reaper=${SOURCE:-xs-reap}
limit=${LIMIT:-200}

bad() {
  printf 'xs-reap: %s\n' "$*" >&2
  exit 2
}

case $age in '' | *[!0-9]*) bad "AGE_MIN must be whole minutes: $age" ;; esac
[ "$age" -ge 1 ] || bad "AGE_MIN must be at least 1 minute: $age"
case $limit in '' | *[!0-9]*) bad "LIMIT must be a number 1-200: $limit" ;; esac
[ "$limit" -ge 1 ] && [ "$limit" -le 200 ] || bad "LIMIT must be between 1 and 200: $limit"
case $apply in '' | 0 | 1) ;; *) bad "APPLY must be 1 or empty: $apply" ;; esac
case $kinds in
'' | *[!a-z_,]*) bad "KINDS must be comma-separated outcomes: $kinds" ;;
esac
[ -f "$SELECT" ] || bad "no selector at $SELECT"
[ -f "$LIST" ] || bad "no list script at $LIST"
command -v jq >/dev/null || bad 'jq is not on PATH'

now=$(date -u +%Y-%m-%dT%H:%M)
cutoff=$(date -u -d "-${age} minutes" +%Y-%m-%dT%H:%M)

# One read path. A failure here is no answer, not an empty ledger: reaping on a
# read that did not happen would close nothing and report a clean sweep.
if ! model=$(env -u SOURCE -u SUBJECT -u CLAIM -u Q -u ID -u LIVE \
  FORMAT=json LIMIT="$limit" bash "$LIST"); then
  printf 'xs-reap: the turn log did not answer; run agents:xs:list for the reason\n' >&2
  exit 2
fi

rows=$(jq -c -f "$SELECT" --arg now "$now" --arg cutoff "$cutoff" --arg kinds "$kinds" <<<"$model") ||
  bad 'the selector could not run'
count=$(jq -r 'length' <<<"$rows")
[ -n "$count" ] || bad 'the selector returned no length'

if [ "$count" -eq 0 ]; then
  printf 'xs-reap: nothing abandoned — no %s lane older than %s min with newer work by its owner\n' \
    "$kinds" "$age"
  exit 0
fi

printf 'xs-reap: %s abandoned lane(s), older than %s min, owner active afterwards\n' "$count" "$age"
if command -v toon >/dev/null; then
  printf '%s\n' "$rows" | toon -e
else
  printf '%s\n' "$rows" | jq -r '.[] | "  \(.ts)  \(.src)  \(.subj)  \(.kind)  \(.age_min)m  after \(.evidence_subj) @ \(.evidence_ts)"'
fi

if [ "$apply" != 1 ]; then
  printf 'xs-reap: dry run — APPLY=1 posts the closing turn for each\n'
  exit 1
fi

failures=0
while IFS= read -r row; do
  subj=$(jq -r '.subj' <<<"$row")
  owner=$(jq -r '.src' <<<"$row")
  since=$(jq -r '.ts' <<<"$row")
  minutes=$(jq -r '.age_min' <<<"$row")
  ev_subj=$(jq -r '.evidence_subj' <<<"$row")
  ev_ts=$(jq -r '.evidence_ts' <<<"$row")
  action="reaped: abandoned ${minutes}m, no entry since ${since}; ${owner} continued on ${ev_subj} at ${ev_ts}, so this lane had nothing of its own to land"
  rationale="Closed by agents:xs:reap, not by the lane's owner: the subject had no entry for ${minutes} minutes while ${owner} posted ${ev_subj} at ${ev_ts}. Reopen by posting on this subject if the order is still live."
  if SUBJECT="$subj" ACTION="$action" RATIONALE="$rationale" OUTCOME=done \
    SOURCE="$reaper" bash "$POST" >/dev/null; then
    printf 'reaped  %s  (owner %s, %sm)\n' "$subj" "$owner" "$minutes"
  else
    printf 'xs-reap: could not post the close for %s\n' "$subj" >&2
    failures=$((failures + 1))
  fi
done < <(printf '%s\n' "$rows" | jq -c '.[]')

[ "$failures" -eq 0 ] || exit 3
printf 'xs-reap: closed %s lane(s)\n' "$count"
exit 0
