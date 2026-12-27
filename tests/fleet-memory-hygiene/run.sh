#!/usr/bin/env bash
# Regression fixture for modules/scripts/fleet-memory-hygiene.py (dry-run only).
# Offline: short token disables xs reads; temp notes tree proves supersession,
# note status contradiction, TTL policy, dry-run marking and APPLY refusal.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(CDPATH='' cd -- "$here/../.." && pwd)
script=$repo/modules/scripts/fleet-memory-hygiene.py
[ -f "$script" ] || { echo "hygiene-test: $script missing" >&2; exit 2; }
command -v jq >/dev/null || { echo "hygiene-test: jq required" >&2; exit 2; }

work=$(mktemp -d "${TMPDIR:-/tmp}/memory-hygiene-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/agent-notes"
cat >"$work/lib/agent-notes/notes.json" <<'JSON'
{"generated":"2026-12-27T00:00:00Z","count":3,"pin":"test","notes":[
 {"note":"a","frame":"f1","kind":"decision","status":"DELIVERED","date":"2026-01-01","title":"Same","summary":"old","refs":[],"supersedes":[]},
 {"note":"b","frame":"f2","kind":"decision","status":"REJECTED","date":"2026-02-01","title":"Same","summary":"rejected","refs":[],"supersedes":["a"]},
 {"note":"c","frame":"f3","kind":"open","status":"OPEN","date":"2026-12-01","title":"Distinct","summary":"open","refs":[],"supersedes":[]}
]}
JSON

export FLEET_MEMORY_ROOT="$work" AGENT_TURNS_TOKEN=short
report=$(python3 "$script")
echo "$report" | jq -e '
  .dry_run == true and .totals.notes == 3
  and .totals.supersession_edges == 1
  and (.contradictions | any(.type == "note_status_conflict"))
  and (.ttl_days.event == 14 and .ttl_days.preference == 0)
  and .totals.would_prune == 1
' >/dev/null || { echo "hygiene-test: report assertions failed" >&2; exit 1; }

if APPLY=1 python3 "$script" >/dev/null 2>&1; then
  echo "hygiene-test: APPLY=1 must be refused" >&2; exit 1
fi
[ "$(find "$work" -type f | wc -l)" -eq 1 ] || { echo "hygiene-test: dry-run mutated tree" >&2; exit 1; }
echo "hygiene-test: ok (4 cases)"
