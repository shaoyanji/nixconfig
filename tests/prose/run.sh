#!/usr/bin/env bash
# Regression fixture for `task checks:prose` (scripts/task/prose-tells.sh).
#
# The gate vocabulary is modules/config/prose-tells.tsv — `delve` is a `gate`
# row, the tell every unslop sweep exists to catch. No surviving break is on
# record (each sweep deletes the word before it can ship), so the mistake is
# seeded: a tracked markdown file in a scratch clone gains one sentence
# carrying the tell, outside any fence and outside the exempt paths. The gate
# must name file:line. Malformed vocabulary shapes must also stop the gate as
# cannot-tell before any scan: a three-field row, a regex grep cannot compile,
# and a reader-only list are all silent-zero drift otherwise. HEAD must stay
# clean.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
command -v git >/dev/null || { echo "fixture: no git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD ||
  { echo "fixture: cannot materialise the tree" >&2; exit 2; }

fail=0

# 1. A seeded gate-row tell must fail, file:line named.
echo 'We delve into the details.' >>"$tmp/wt/MANUAL.md"
out=$(cd "$tmp/wt" && bash scripts/task/prose-tells.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'MANUAL.md' <<<"$out" ; then
  echo "ok   seeded tell refused, file named"
else
  echo "FAIL seeded tree: rc=$rc — expected a tell refusal"; echo "$out" | tail -6; fail=1
fi

# 2. A malformed vocabulary row is cannot-tell, never a scan result. The
#    three-field row is the silent shape: it would otherwise drop its mode.
printf '7\tdelve\t\\bdelve\\b\n' >"$tmp/malformed.tsv"
out=$(PROSE_TELLS="$tmp/malformed.tsv" bash "$repo/scripts/task/prose-tells.sh" 2>&1); rc=$?
if [ $rc -eq 2 ] && grep -q 'expected 4 tab-separated fields' <<<"$out"; then
  echo "ok   malformed vocabulary refused as cannot-tell"
else
  echo "FAIL malformed vocabulary: rc=$rc — expected exit 2 naming the row shape"; echo "$out" | tail -6; fail=1
fi

# 3. An invalid gate regex is cannot-tell. Before the validator, grep's exit 2
#    was folded into "no hits", so the gate printed clean after naming the error.
printf '7\tdelve\t\\bdelv(e\\b\tgate\n' >"$tmp/invalid-regex.tsv"
out=$(PROSE_TELLS="$tmp/invalid-regex.tsv" bash "$repo/scripts/task/prose-tells.sh" 2>&1); rc=$?
if [ $rc -eq 2 ] && grep -q 'invalid regex' <<<"$out"; then
  echo "ok   invalid gate regex refused as cannot-tell"
else
  echo "FAIL invalid gate regex: rc=$rc — expected exit 2 naming the regex"; echo "$out" | tail -6; fail=1
fi

# 4. A reader-only vocabulary is cannot-tell: the scan would have no machine
#    rows left to enforce while still printing clean.
printf '7\tdelve\t\\bdelve\\b\treader\n' >"$tmp/reader-only.tsv"
out=$(PROSE_TELLS="$tmp/reader-only.tsv" bash "$repo/scripts/task/prose-tells.sh" 2>&1); rc=$?
if [ $rc -eq 2 ] && grep -q 'no gate rows' <<<"$out"; then
  echo "ok   reader-only vocabulary refused as cannot-tell"
else
  echo "FAIL reader-only vocabulary: rc=$rc — expected exit 2 naming no gate rows"; echo "$out" | tail -6; fail=1
fi

# 5. The current tree passes.
if bash "$repo/scripts/task/prose-tells.sh" >/dev/null 2>&1; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; fail=1
fi

[ $fail -eq 0 ] && echo "prose:test: all cases pass"
exit $fail
