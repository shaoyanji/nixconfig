#!/usr/bin/env bash
# checks:agents:xs-reap — the reaper closes abandoned lanes and nothing else.
#
# The incident (2026-11-30): 32 subjects read live on the xs ledger, 30 of them
# steward dispatch lanes minted in the previous five hours. Each had a fresh
# subject per cycle (`steward-p<n>-<date>-<hhmm>`), so a completed rebase/gate/push
# order left its own subject `in_progress` forever, the next reader saw the order
# still open, and the next dispatch re-issued it. The lanes were not stuck; the
# claims were unclosed.
#
# Offline: a fixture event stream in, the same read model agents use out, then
# scripts/task/xs-reap-select.jq. No token, endpoint or secrets plane. Cases 5 and
# 6 are the negative controls — with the evidence rule or the age rule stripped
# from a copy of the selector, the lane it protects must become selectable, or
# these cases cannot detect the rule they were written for.
#
# Exit 0 = every case held, 1 = one did not, 2 = cannot run (no jq or selector).
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
MODEL=${XS_TURN_QUERY_TEMPLATE:-$ROOT/scripts/task/xs-turn-query.jq}
SELECT=${XS_REAP_SELECT:-$ROOT/scripts/task/xs-reap-select.jq}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/xs-reap-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

command -v jq >/dev/null || { echo "xs-reap-test: jq is not on PATH" >&2; exit 2; }
[ -f "$MODEL" ] || { echo "xs-reap-test: no read model at $MODEL" >&2; exit 2; }
[ -f "$SELECT" ] || { echo "xs-reap-test: no selector at $SELECT" >&2; exit 2; }

fail() { printf 'xs-reap-test: FAIL: %s\n' "$*" >&2; exit 1; }

# Lane shapes the reaper must tell apart:
#   old-alive    abandoned after its owner moved on  -> reaped
#   fresh        ten minutes old, owner still on it  -> not reaped
#   old-silent   owner went silent mid-turn          -> not reaped
#   old-blocked  unresolved for another reason       -> not reaped by default
#   fresh-super  ten minutes old, owner active after  -> not reaped (age alone
#                must not choose, which is what the age control proves)
events=$(jq -cn '[
  {id:"a", ts:"2029-12-31T21:30:00Z", source:"hermes", subject:"nixconfig:lane-old-alive",
   action:"start: rebase, gate, push", outcome:"in_progress",
   claims:["hosts/lumi"], files_changed:[]},
  {id:"b", ts:"2029-12-31T23:30:00Z", source:"hermes", subject:"nixconfig:lane-successor",
   action:"landed: the same order, closed", outcome:"done",
   claims:["hosts/lumi"], files_changed:[]},
  {id:"c", ts:"2030-01-01T00:20:00Z", source:"hermes", subject:"nixconfig:lane-fresh",
   action:"start: just claimed", outcome:"in_progress",
   claims:["flake/"], files_changed:[]},
  {id:"d", ts:"2029-12-31T21:00:00Z", source:"devin", subject:"nixconfig:lane-old-silent",
   action:"start: then the pane died", outcome:"in_progress",
   claims:["modules"], files_changed:[]},
  {id:"e", ts:"2029-12-31T20:00:00Z", source:"tmux-pane-steward", subject:"nixconfig:lane-old-blocked",
   action:"start: needs a decision", outcome:"blocked: waiting on the operator",
   claims:["docs"], files_changed:[]},
  {id:"f", ts:"2029-12-31T23:00:00Z", source:"tmux-pane-steward", subject:"nixconfig:lane-elsewhere",
   action:"landed: other work", outcome:"done",
   claims:["docs/history"], files_changed:[]},
  {id:"g", ts:"2030-01-01T00:10:00Z", source:"micro-turn", subject:"nixconfig:lane-fresh-superseded",
   action:"start: ten minutes ago", outcome:"in_progress",
   claims:["docs"], files_changed:[]},
  {id:"h", ts:"2030-01-01T00:25:00Z", source:"micro-turn", subject:"nixconfig:lane-micro-successor",
   action:"landed: moved on", outcome:"done",
   claims:["docs"], files_changed:[]}
]')
envelope=$(jq -cn --argjson ev "$events" \
  '{count: ($ev | length), scanned: ($ev | length), truncated: false, events: $ev}')

model=$(jq -c -f "$MODEL" \
  --arg repo "" --arg subject "" --arg source "" --arg q "" --arg id "" --arg claim "" \
  --argjson display 20 --arg cutoff "2000-01-01T00:00:00Z" --arg staleDays 7 \
  --arg liveonly "" <<<"$envelope")

reap() { # reap <selector> <now> <cutoff> <kinds>; prints the selected rows
  jq -c -f "$1" --arg now "$2" --arg cutoff "$3" --arg kinds "$4" <<<"$model"
}

NOW="2030-01-01T00:30"
CUTOFF="2029-12-31T23:00"
rows=$(reap "$SELECT" "$NOW" "$CUTOFF" "in_progress")
subj() { jq -r --arg s "$1" '[.[] | select(.subj == $s)] | length' <<<"$2"; }

# 1. the abandoned lane is selected, with the age the rule computed.
[ "$(subj "nixconfig:lane-old-alive" "$rows")" = 1 ] ||
  fail "a lane 180 min old whose owner posted newer work was not selected"
[ "$(jq -r '.[] | select(.subj == "nixconfig:lane-old-alive") | .age_min' <<<"$rows")" = 180 ] ||
  fail "the age of the abandoned lane is not 180 minutes: $(jq -r '.[] | select(.subj == "nixconfig:lane-old-alive") | .age_min' <<<"$rows")"
[ "$(jq -r '.[] | select(.subj == "nixconfig:lane-old-alive") | .evidence_subj' <<<"$rows")" = "nixconfig:lane-successor" ] ||
  fail "the evidence turn was not named"

# 2. a fresh claim is live work, not an abandoned lane, even when its owner has
#    posted something else since.
[ "$(subj "nixconfig:lane-fresh" "$rows")" = 0 ] ||
  fail "a ten-minute-old claim was selected for reaping"
[ "$(subj "nixconfig:lane-fresh-superseded" "$rows")" = 0 ] ||
  fail "a ten-minute-old claim with a later turn by its owner was selected for reaping"

# 3. a silent owner is a crashed lane, and only its owner or the operator may
#    close that: nothing here touches it.
[ "$(subj "nixconfig:lane-old-silent" "$rows")" = 0 ] ||
  fail "a lane whose owner went silent was reaped — a crashed claim is not abandoned"

# 4. blocked is a different question, so it needs an explicit KINDS.
[ "$(subj "nixconfig:lane-old-blocked" "$rows")" = 0 ] ||
  fail "a blocked lane was reaped without being asked for"
blocked=$(reap "$SELECT" "$NOW" "$CUTOFF" "in_progress,blocked")
[ "$(subj "nixconfig:lane-old-blocked" "$blocked")" = 1 ] ||
  fail "KINDS=in_progress,blocked did not select the blocked lane"

# 5. negative control: neutralise the evidence rule and the silent owner becomes
#    reapable, because age alone is then doing the choosing.
grep -q 'select((\$later | length) > 0)' "$SELECT" ||
  fail "the selector has no evidence rule to strip"
sed 's#select(($later | length) > 0)#select(true)#' "$SELECT" >"$TMP/no-evidence.jq"
grep -q 'select((\$later | length) > 0)' "$TMP/no-evidence.jq" &&
  fail "the evidence strip did not apply; the control is meaningless"
stripped=$(reap "$TMP/no-evidence.jq" "$NOW" "$CUTOFF" "in_progress")
[ "$(subj "nixconfig:lane-old-silent" "$stripped")" = 1 ] ||
  fail "without the evidence rule the silent lane was still protected — the control cannot see the rule"

# 6. negative control: neutralise the age rule and the fresh claim is selected.
grep -q 'select(\.ts\[0:16\] <= (\$cutoff\[0:16\]))' "$SELECT" ||
  fail "the selector has no age rule to strip"
sed 's#select(\.ts\[0:16\] <= (\$cutoff\[0:16\]))#select(true)#' "$SELECT" >"$TMP/no-age.jq"
stripped=$(reap "$TMP/no-age.jq" "$NOW" "$CUTOFF" "in_progress")
[ "$(subj "nixconfig:lane-fresh-superseded" "$stripped")" = 1 ] ||
  fail "without the age rule the fresh superseded claim was not selected — the control cannot see the rule"
[ "$(subj "nixconfig:lane-fresh" "$stripped")" = 0 ] ||
  fail "the age control selected a claim with no later turn by its owner — the evidence rule leaked"

printf 'xs-reap-test: PASS: abandoned lane selected, fresh and silent lanes protected, blocked needs KINDS, both controls fire\n'
