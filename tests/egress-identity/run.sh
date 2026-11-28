#!/usr/bin/env bash
# Regression fixture for `task checks:egress:identity` — the gate must refuse
# the note's own pre-correction text and accept the corrected one.
#
# Cases: past note (real drift) fails naming the address; the AS-only note
# passes; the live AGENTS.nix passes; a file without the note cannot evaluate.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/egress-identity-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

out="$(bash "$gate" "$here/past-egress-note.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '79\.215\.107\.59'; then
  echo "ok   past note refused, address named, exit 1"
else
  echo "FAIL past note: rc=$rc — expected exit 1 naming 79.215.107.59"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

out="$(bash "$gate" "$here/as-only.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   AS-only note accepted, loopback exempt, exit 0"
else
  echo "FAIL as-only note: rc=$rc — expected exit 0"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

out="$(bash "$gate" "$repo/AGENTS.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   live AGENTS.nix accepted, exit 0"
else
  echo "FAIL live AGENTS.nix: rc=$rc — expected exit 0"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

printf '{\n  other-note = { body = "nothing here"; };\n}\n' >"$tmp/no-note.nix"
out="$(bash "$gate" "$tmp/no-note.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "ok   missing note cannot evaluate, exit 2"
else
  echo "FAIL missing note: rc=$rc — expected exit 2"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

exit "$fail"
