#!/usr/bin/env bash
# Regression fixture for `task checks:repo:agents-ceiling` — the ceiling must
# fire on the worktree file, and it must refuse a tree that lost the number.
#
# The drift this exists for: the ceiling lives in `scripts/task/repo-blobs.sh`
# and only `--index`/`--push` consult it, while `checks:repo:blobs` runs
# `--history`, which skips AGENTS.nix by design. A 521,054-byte AGENTS.nix
# therefore passed every gate on 2026-11-28 — history is the record, and the
# file was never staged in a sweep.
#
# Cases: the live tree fits; a file far under the ceiling fits; a file exactly
# at the ceiling fits (the rule is `over`, not `at`); one byte over and a large
# overshoot each exit 1 naming both numbers and the trim; `AGENTS_CEILING=`
# moves the line in both directions, so the value is read rather than assumed;
# a tree with no AGENTS.nix, and a repo-blobs.sh that lost the AGENTS_CEILING
# line, each exit 2.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/agents-ceiling-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ceiling="$(sed -n 's/^AGENTS_CEILING="\${AGENTS_CEILING:-\([0-9][0-9]*\)}".*/\1/p' \
  "$repo/scripts/task/repo-blobs.sh" | head -n 1)"
case "$ceiling" in
  '' | *[!0-9]*)
    echo "fixture: repo-blobs.sh declares no numeric AGENTS_CEILING" >&2
    exit 2
    ;;
esac

seed() { # seed DIR BYTES — a tree with repo-blobs.sh and a file of exactly BYTES
  mkdir -p "$1/scripts/task"
  cp "$repo/scripts/task/repo-blobs.sh" "$1/scripts/task/"
  head -c "$2" /dev/zero | tr '\0' 'x' >"$1/AGENTS.nix"
  size="$(wc -c <"$1/AGENTS.nix" | tr -d '[:space:]')"
  [ "$size" = "$2" ] || {
    echo "fixture: seeded $size bytes, wanted $2" >&2
    exit 2
  }
}

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

# Case 1 — the live tree.
out="$(bash "$gate" "$repo" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'to spare'; then
  echo "ok   live tree fits, headroom printed, exit 0"
else
  report "live tree: rc=$rc — expected exit 0" "$out"
fi

# Case 2 — well under the ceiling.
seed "$tmp/small" 4096
out="$(bash "$gate" "$tmp/small" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   a short file fits, exit 0"
else
  report "short file: rc=$rc — expected exit 0" "$out"
fi

# Case 3 — exactly at the ceiling is a pass; the rule is `over`.
seed "$tmp/at" "$ceiling"
out="$(bash "$gate" "$tmp/at" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '0 to spare'; then
  echo "ok   a file exactly at the ceiling fits, exit 0"
else
  report "at the ceiling: rc=$rc — expected exit 0 with 0 to spare" "$out"
fi

# Case 4 — one byte over.
seed "$tmp/over1" "$((ceiling + 1))"
out="$(bash "$gate" "$tmp/over1" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "ceiling $ceiling (trim 1)"; then
  echo "ok   one byte over refused, exit 1"
else
  report "one over: rc=$rc — expected exit 1 naming trim 1" "$out"
fi

# Case 5 — the overshoot that started this, 1500 bytes.
seed "$tmp/over2" "$((ceiling + 1500))"
out="$(bash "$gate" "$tmp/over2" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'agents-ceiling' &&
  printf '%s' "$out" | grep -q 'trim 1500'; then
  echo "ok   a 1500-byte overshoot refused, exit 1 naming the trim"
else
  report "1500 over: rc=$rc — expected exit 1 naming agents-ceiling and trim 1500" "$out"
fi

# Case 6 — AGENTS_CEILING moves the line both ways, so the value is read.
seed "$tmp/env" 1000
out="$(AGENTS_CEILING=1000 bash "$gate" "$tmp/env" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   an overridden ceiling admits a file exactly at it, exit 0"
else
  report "override at: rc=$rc — expected exit 0" "$out"
fi
out="$(AGENTS_CEILING=999 bash "$gate" "$tmp/env" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'ceiling 999 (trim 1)'; then
  echo "ok   an overridden ceiling refuses one byte over, exit 1"
else
  report "override over: rc=$rc — expected exit 1" "$out"
fi

# Case 7 — nothing to measure.
mkdir -p "$tmp/empty"
out="$(bash "$gate" "$tmp/empty" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no AGENTS.nix'; then
  echo "ok   a tree with no AGENTS.nix cannot tell, exit 2"
else
  report "no notes: rc=$rc — expected exit 2" "$out"
fi

# Case 8 — the ceiling's holder lost the line.
seed "$tmp/noline" 4096
sed -i '/^AGENTS_CEILING=/d' "$tmp/noline/scripts/task/repo-blobs.sh"
if grep -q '^AGENTS_CEILING=' "$tmp/noline/scripts/task/repo-blobs.sh"; then
  echo "fixture: the AGENTS_CEILING line was not dropped" >&2
  exit 2
fi
out="$(bash "$gate" "$tmp/noline" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'no numeric AGENTS_CEILING'; then
  echo "ok   a holder without the ceiling cannot tell, exit 2"
else
  report "no ceiling line: rc=$rc — expected exit 2" "$out"
fi

exit "$fail"
