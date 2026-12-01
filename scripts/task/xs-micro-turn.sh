#!/usr/bin/env bash
# xs-micro-turn — a turn small enough to be a route, not a brief.
#
# The watcher used to paste full task prose into every pane. A micro-turn is
# the same ledger row with the fat trimmed: SUBJECT carries repo + task id,
# CLAIM the paths, ACTION one line a pane can read as the route. The pane
# pulls the full frame from xs itself; nothing else rides along.
#
# Env:  SUBJECT=<repo>:<id>   ACTION=<one line, <=72 chars>
#       CLAIM=<paths,csv>     OUTCOME=in_progress|done|blocked:|failed:
#       SOURCE=<agent> (default: micro-turn)  RATIONALE= (only when needed)
# Exit: the xs-post exit (2 bad input, 3 no token, 4 queued, 5 rejected).
#
# Transport stays `task agents:xs:post` — this renders through the same
# scripts/task/xs-turn.jq schema, no second turn format exists.
set -euo pipefail

die() { printf 'xs-micro-turn: %s\n' "$*" >&2; exit 2; }

subject=${SUBJECT:-}
action=${ACTION:-}
claim=${CLAIM:-}
outcome=${OUTCOME:-in_progress}
source_name=${SOURCE:-micro-turn}
rationale=${RATIONALE:-}

[ -n "$subject" ] || die "SUBJECT=<repo>:<id> is required"
case "$subject" in *:*) ;; *) die "SUBJECT needs the <repo>:<id> form" ;; esac
[ -n "$action" ] || die "ACTION is required — one line the pane can route on"

# One line, hard cap: past ~60 chars the action stops being a route token and
# starts being a brief, which is the burn this scheme exists to end.
action=$(printf '%s' "$action" | tr '\n' ' ')
if [ "${#action}" -gt 72 ]; then
  action=${action:0:69}…
  printf 'xs-micro-turn: ACTION truncated to 72 chars\n' >&2
fi

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"

# A route claim for work a done turn already names is a phantom row: the pane's
# done supersedes the claim, but until it does the ledger reads as a lane nobody
# is driving (measured 2026-12-01: a p2-1153 route claim outlived the pane's done
# on the same subject). So the claim is posted only while the lane is unlanded.
# "Names the lane" is the same task number on a done turn whose words all appear
# in the id, or that number with today's claims overlapping CLAIM=. The number is
# what keeps a sibling lane apart: p3-1153-lumi-sync is not the delphi lane. The
# read is unfiltered by this turn's own SUBJECT, or it would find only itself.
lane_landed() {
  local json
  json=$(SUBJECT= Q= ID= REPO="${subject%%:*}" LIMIT=50 FORMAT=json task agents:xs:list 2>/dev/null) || return 1
  printf '%s' "$json" | jq -r --arg id "${subject#*:}" --arg claim "$claim" \
    --arg today "$(date -u +%Y-%m-%d)" '
    def toks: [splits("-") | select(length >= 2)];
    def words: [toks[] | select(test("^[0-9]+$") | not) | select(length >= 3)];
    def nums: [toks[] | select(test("^[0-9]+$"))];
    ($id | words) as $w | ($id | nums) as $n
    | [ .turns[]?
        | select(.out == "done")
        | (.subj | words) as $tw | (.subj | nums) as $tn
        | select(
            ([$n[] as $x | $tn[] | select(. == $x)] | length) >= 1
            and (((($w | length) > 0)
                  and ([$w[] as $x | $tw[] | select(. == $x)] | length) == ($w | length))
                 or ($claim != "" and .ts[0:10] == $today
                     and ((.claims // "") | ascii_downcase | contains($claim | ascii_downcase)))))
        | "\(.ts) \(.subj) \(.id)" ]
    | first // ""
  ' 2>/dev/null
}

if [ "$outcome" = "in_progress" ] && landed=$(lane_landed) && [ -n "$landed" ]; then
  printf 'xs-micro-turn: claim skipped — a done turn already names %s: %s\n' "$subject" "$landed" >&2
  exit 0
fi

SUBJECT="$subject" ACTION="$action" OUTCOME="$outcome" SOURCE="$source_name" \
  CLAIMS="$claim" RATIONALE="$rationale" \
  exec task agents:xs:post
