#!/usr/bin/env bash
# checks:agents:xs-claims — the overlap gate reads what a lane edited, not only
# what it claimed.
#
# The incident (2026-11-29): one lane claimed `hosts/lumi` and committed
# `AGENTS.nix`; two AGENTS.nix commits landed 49 s apart from different agents and
# the second rebased into an add/add conflict. `agents:xs:list CLAIM=` compared
# `claims` only, so the lane already inside AGENTS.nix was invisible to it.
#
# Offline: a fixture event stream in, the read model out. No token, endpoint or
# secrets plane. Case 5 is the negative control — the same fixture against a copy
# of the model with the file list stripped from a turn's area must come back clear,
# or these cases cannot detect the drift they were written for.
#
# Exit 0 = every case held, 1 = one did not, 2 = cannot run (no jq or model).
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
MODEL=${XS_TURN_QUERY_TEMPLATE:-$ROOT/scripts/task/xs-turn-query.jq}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/xs-claims-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

command -v jq >/dev/null || { echo "xs-claims-test: jq is not on PATH" >&2; exit 2; }
[ -f "$MODEL" ] || { echo "xs-claims-test: no read model at $MODEL" >&2; exit 2; }

fail() { printf 'xs-claims-test: FAIL: %s\n' "$*" >&2; exit 1; }

# The fixture. lane-a is the incident: it claims one area and edits another.
# lane-b declares no claim at all, only the file it touched. lane-c is closed
# (done), so its paths must not clash. lane-d is a claim that its own file fits.
events=$(jq -cn '[
  {id:"a", ts:"2026-11-29T14:10:00Z", source:"hermes", subject:"nixconfig:lane-a",
   action:"declared lumi, edited the notes", outcome:"in_progress",
   claims:["hosts/lumi"], files_changed:["AGENTS.nix"]},
  {id:"b", ts:"2026-11-29T14:11:00Z", source:"devin", subject:"nixconfig:lane-b",
   action:"no claim, one file", outcome:"in_progress",
   claims:[], files_changed:["scripts/task/xs-turn-query.jq"]},
  {id:"c", ts:"2026-11-29T14:12:00Z", source:"buffy", subject:"nixconfig:lane-c",
   action:"landed and closed", outcome:"done",
   claims:["docs"], files_changed:["docs/history/old.md"]},
  {id:"d", ts:"2026-11-29T14:13:00Z", source:"agy", subject:"nixconfig:lane-d",
   action:"claim covers its file", outcome:"in_progress",
   claims:["flake/check-inventory.nix"], files_changed:["flake/check-inventory.nix"]}
]')
envelope=$(jq -cn --argjson ev "$events" \
  '{count: ($ev | length), scanned: ($ev | length), truncated: false, events: $ev}')

render() { # render <model> <claim>; prints the read model for the fixture
  jq -c -f "$1" \
    --arg repo "" --arg subject "" --arg source "" --arg q "" --arg id "" --arg claim "$2" \
    --argjson display 20 --arg cutoff "2000-01-01T00:00:00Z" --arg staleDays 7 \
    --arg liveonly "" <<<"$envelope"
}

# 1. the incident: CLAIM=AGENTS.nix must collide with the lane that claimed
#    somewhere else and edited AGENTS.nix.
out=$(render "$MODEL" "AGENTS.nix")
[ "$(jq -r '.verdict.state' <<<"$out")" = live ] ||
  fail "a turn that claimed hosts/lumi and edited AGENTS.nix did not collide with CLAIM=AGENTS.nix"
jq -e '.verdict.text | test("AGENTS\\.nix") and test("nixconfig:lane-a")' <<<"$out" >/dev/null ||
  fail "the collision did not name the path or the subject: $(jq -r '.verdict.text' <<<"$out")"

# 2. a declared claim still collides, as before.
[ "$(render "$MODEL" "hosts/lumi" | jq -r '.verdict.state')" = live ] ||
  fail "a declared claim stopped colliding"

# 3. a turn with no claim at all is its edited paths.
[ "$(render "$MODEL" "scripts/task" | jq -r '.verdict.state')" = live ] ||
  fail "a claimless turn's edited path did not collide"

# 4. a done turn's paths are history, not a live claim.
[ "$(render "$MODEL" "docs/history" | jq -r '.verdict.state')" != live ] ||
  fail "a done turn's edited path was treated as live"

# 5. negative control: strip the file list from the area and case 1 must go clear.
STRIPPED=$TMP/stripped.jq
sed 's|^def area(\$e): .*|def area($e): [($e.claims // [])[]?];|' "$MODEL" >"$STRIPPED"
grep -q '^def area(\$e):.*files_changed' "$MODEL" ||
  fail "the model's area does not read files_changed — there is nothing to strip"
if grep -q '^def area(\$e):.*files_changed' "$STRIPPED"; then
  fail "the strip did not apply; the negative control is meaningless"
fi
[ "$(render "$STRIPPED" "AGENTS.nix" | jq -r '.verdict.state')" != live ] ||
  fail "the stripped model still collides — these cases cannot detect claim drift"

# 6. drift is reported per live turn: the file no claim covers, and nothing when
#    a claim does cover it.
out=$(render "$MODEL" "unrelated/path")
[ "$(jq -r '.live[] | select(.subj == "nixconfig:lane-a") | .drift' <<<"$out")" = "AGENTS.nix" ] ||
  fail "lane-a's uncovered AGENTS.nix was not reported as drift"
[ "$(jq -r '.live[] | select(.subj == "nixconfig:lane-d") | .drift' <<<"$out")" = "" ] ||
  fail "a file its own claim covers was reported as drift"

printf 'xs-claims-test: PASS: edited paths collide, claims still collide, done turns do not, drift named, strip detected\n'
