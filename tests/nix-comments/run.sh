#!/usr/bin/env bash
# Regression fixture for `task checks:nix:comments`
# (scripts/task/nix-comments.sh).
#
# Two breaks, one seeded and one replayed. The gate resolves every `task <name>`
# a Nix comment cites against the recipe table, so a cite to a recipe that does
# not exist is a pointer to nothing; no such break is on record, so that one is
# seeded. The other is history, checked out rather than retold: 2ca9a316 carried
# `6513/6495` header lines and shipped no gate that could refuse them — the
# comparison lived in `.githooks/pre-commit`, per-clone and skippable — so the
# tree went green. The gate must refuse that tree and the pointer, and HEAD must
# stay clean.
#
# A third break is the classifier's subtlest logic: a `#` inside a multi-line
# '' string is content, not a comment, and the ''$ escape must not flip the
# toggle. The seed plants three fake comments inside a valid string binding —
# one citing a recipe that does not exist, so a leak fails pointer resolution
# as well as the count — and one real comment as the positive control, so the
# arithmetic is exact: the count moves by one or the toggle leaked.
#
# Three more seeded breaks cover the gate's remaining refusals: a dangling path
# cite (the painted door the census always measured and the gate never read), a
# decorative rule line, and one ISO-date comment breaching the dated ceiling
# from below.
#
# The seeded case edits a tracked file in a scratch clone so the flake source
# carries it; the clone is reset between cases. The replay checks the past
# commit out as its own clone and runs today's gate there.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
for tool in git jq; do
  command -v "$tool" >/dev/null || { echo "fixture: no $tool" >&2; exit 2; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD ||
  { echo "fixture: cannot materialise the tree" >&2; exit 2; }
# The clone is HEAD's tree plus the gate the author is editing: judging a
# ceiling with the script HEAD records would pass a change to the script itself.
# Committed, the two are the same file.
cp "$repo/scripts/task/nix-comments.sh" "$tmp/wt/scripts/task/nix-comments.sh"

fail=0

# 1. A seeded dangling task pointer must fail, named.
echo '# see task nope:zzz' >>"$tmp/wt/flake/check-inventory.nix"
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'nope:zzz' <<<"$out" ; then
  echo "ok   seeded cite refused, pointer named"
else
  echo "FAIL seeded tree: rc=$rc — expected unresolved pointer"; echo "$out" | tail -6; fail=1
fi

# 2. The real past tree, not a retelling of it: 2ca9a316 carried `6513/6495`
#    header lines, and its own copy of this gate printed that pair and exited 0,
#    which is how the drift landed. Same tree, today's gate: the breach must be
#    named and refused. Both numbers are that commit's own.
# Reset only the seeded file: a whole-tree checkout would also restore HEAD's
# copy of the gate script over the working tree's.
git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1
fixture_tree "$tmp/past" 2ca9a316 ||
  { echo "fixture: cannot materialise the past tree" >&2; exit 2; }
out=$(cd "$tmp/past" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '6513/6495' <<<"$out"; then
  echo "ok   2ca9a316's own gate waved 6513/6495 through — the hole reproduced"
else
  echo "FAIL past tree: rc=$rc — that commit's gate no longer passes the drift"; echo "$out" | tail -8; fail=1
fi
cp "$repo/scripts/task/nix-comments.sh" "$tmp/past/scripts/task/nix-comments.sh"
# "Today's gate" is the entrypoint plus its eval library: the past tree's own
# iets.sh predates the probe/nix-fallback, so on a host where the iets evaluator
# thread cannot spawn (lumi, 960 MiB) the copied entrypoint would panic in the
# past binary instead of measuring the census it is under test to refuse.
cp "$repo/scripts/task/lib/iets.sh" "$tmp/past/scripts/task/lib/iets.sh"
out=$(cd "$tmp/past" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'prose over the ceiling: 6513 > 6495' <<<"$out"; then
  echo "ok   2ca9a316 refused by today's gate on the header ceiling"
else
  echo "FAIL past tree: rc=$rc — expected the header breach 6513 > 6495"; echo "$out" | tail -8; fail=1
fi

# 3. A ceiling left ABOVE the count: the ratchet's other direction. The policy
#    says a cleanup lowers the number in the same commit, so a ceiling three over
#    the measurement silently re-grants the lines this tree gave up.
git -C "$tmp/wt" checkout -- flake/check-inventory.nix flake/nix-comments.nix >/dev/null 2>&1
census=$(cd "$tmp/wt" && nix eval --json .#nixComments 2>/dev/null)
measured=$(jq -r '.header' <<<"$census")
dated=$(jq -r '.dated' <<<"$census")
if [ -z "$measured" ] || [ "$measured" = null ]; then
  echo "FAIL stale seed: could not read the census"; fail=1
else
  # Exact first, so only the header number under test is stale.
  sed -i "s/ceiling = [0-9]*;/ceiling = $measured;/; s/datedCeiling = [0-9]*;/datedCeiling = $dated;/" \
    "$tmp/wt/flake/nix-comments.nix"
  sed -i "s/ceiling = [0-9]*;/ceiling = $((measured + 3));/" "$tmp/wt/flake/nix-comments.nix"
  out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
  if [ $rc -eq 1 ] && grep -q 'the ceiling is stale' <<<"$out" ; then
    echo "ok   a ceiling above the count is refused as stale"
  else
    echo "FAIL stale tree: rc=$rc — expected a stale ceiling"; echo "$out" | tail -6; fail=1
  fi
fi

# 4. The dated half answers to the same rule.
if [ -z "$dated" ] || [ "$dated" = null ]; then
  echo "FAIL dated seed: could not read the census"; fail=1
else
  git -C "$tmp/wt" checkout -- flake/nix-comments.nix >/dev/null 2>&1
  sed -i "s/ceiling = [0-9]*;/ceiling = $measured;/; s/datedCeiling = [0-9]*;/datedCeiling = $((dated + 2));/" \
    "$tmp/wt/flake/nix-comments.nix"
  out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
  if [ $rc -eq 1 ] && grep -q 'the dated ceiling is stale' <<<"$out" ; then
    echo "ok   a dated ceiling above the count is refused as stale"
  else
    echo "FAIL dated tree: rc=$rc — expected a stale dated ceiling"; echo "$out" | tail -6; fail=1
  fi
fi
git -C "$tmp/wt" checkout -- flake/nix-comments.nix >/dev/null 2>&1

# 4b. The multi-line-string toggle: a # inside a '' string is content, not a
#     comment. The seed plants three fake comments inside a valid string binding
#     — one citing task nope:zzz, so a leak fails pointer resolution too — plus
#     an escape line (''${x}) that must not flip the toggle, and one real
#     comment after the file's closing brace as the positive control. Exact
#     arithmetic: the gate must count H0+1 headers, no more, and never see the
#     pointer. A toggle regression reads as a larger count or a dangling cite.
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1)
h0=$(sed -n 's/^nix comments: .*— [0-9]* pointers, [0-9]* shadow, \([0-9]*\)\/.*header.*/\1/p' <<<"$out")
c0=$(sed -n 's/^nix comments: .*— [0-9]* pointers, [0-9]* shadow, [0-9]*\/\([0-9]*\) header.*/\1/p' <<<"$out")
if [ -z "$h0" ] || [ -z "$c0" ]; then
  echo "FAIL toggle seed: the gate's count line did not parse"; echo "$out" | head -2; fail=1
else
  python3 - "$tmp/wt/flake/check-inventory.nix" <<'SEED'
import sys
path = sys.argv[1]
src = open(path).read()
seed = """  toggleFixture = ''
    # not a comment — inside a string, it is content
    # task nope:zzz must stay invisible in here
    escape line: ''${x} must not flip the toggle
    # still inside — must not count either
  '';
"""
idx = src.rindex('}')
src = src[:idx] + seed + src[idx:]
open(path, 'w').write(src + '# the positive control comment\n')
SEED
  out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
  want=$((h0 + 1))
  if [ $rc -eq 1 ] \
    && grep -q "prose over the ceiling: $want > $c0" <<<"$out" \
    && ! grep -q 'nope:zzz' <<<"$out"; then
    echo "ok   string-content comments stay invisible; the escape does not flip the toggle"
  else
    echo "FAIL toggle tree: rc=$rc — wanted exactly $want > $c0 and no nope:zzz"; echo "$out" | tail -6; fail=1
  fi
  git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1
fi

# 5. A dangling path cite: `docs/nowhere-xyzzy.md` tokens as a path pointer —
#    the line escapes the header ceiling as a "pointer" while pointing nowhere,
#    the same painted door as a dangling task name. The census has always
#    computed unresolvedPaths; the gate must refuse it.
echo '# see docs/nowhere-xyzzy.md for the detail' >>"$tmp/wt/flake/check-inventory.nix"
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'nowhere-xyzzy' <<<"$out"; then
  echo "ok   seeded path cite refused, file named"
else
  echo "FAIL path tree: rc=$rc — expected unresolved path pointer"; echo "$out" | tail -6; fail=1
fi
git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1

# 6. A decorative rule line: a banner of '=' with no text classifies `rule`,
#    enforced at zero and never before seeded.
echo '# ============' >>"$tmp/wt/flake/check-inventory.nix"
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'decorative rule lines' <<<"$out"; then
  echo "ok   a decorative banner is refused as a rule line"
else
  echo "FAIL rule tree: rc=$rc — expected decorative rule lines"; echo "$out" | tail -6; fail=1
fi
git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1

# 7. The dated ceiling breached from below: the stale-direction cases cover a
#    ceiling above the count; one seeded ISO-date comment pushes the count over
#    the exact ceiling — dated outranks pointer in the kind cascade, so even a
#    cited line counts here.
echo '# 2026-12-04 a seeded date, no citation' >>"$tmp/wt/flake/check-inventory.nix"
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'dated commentary over its ceiling' <<<"$out"; then
  echo "ok   one seeded date breaches the dated ceiling"
else
  echo "FAIL dated tree: rc=$rc — expected dated commentary over its ceiling"; echo "$out" | tail -6; fail=1
fi
git -C "$tmp/wt" checkout -- flake/check-inventory.nix >/dev/null 2>&1

# 8. The shadow exemption: a *.shadow.nix is a retired-code store, comments are
#    its payload — counted as shadow, outside the header ceiling. The seed is a
#    new staged file (flakes only census indexed files) carrying eight pure
#    prose lines: enough that a misclassification regression breaches the exact
#    header ceiling, so the exemption proves itself by the count not moving.
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1)
h0=$(sed -n 's/^nix comments: .*— [0-9]* pointers, [0-9]* shadow, \([0-9]*\)\/.*header.*/\1/p' <<<"$out")
s0=$(sed -n 's/^nix comments: .*— [0-9]* pointers, \([0-9]*\) shadow,.*/\1/p' <<<"$out")
if [ -z "$h0" ] || [ -z "$s0" ]; then
  echo "FAIL shadow seed: the gate's count line did not parse"; echo "$out" | head -2; fail=1
else
  probe="$tmp/wt/flake/fixture-probe.shadow.nix"
  for n in 1 2 3 4 5 6 7 8; do
    echo "# retired prose line number $n, no citation of anything at all" >>"$probe"
  done
  git -C "$tmp/wt" add flake/fixture-probe.shadow.nix 2>/dev/null
  out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
  h1=$(sed -n 's/^nix comments: .*— [0-9]* pointers, [0-9]* shadow, \([0-9]*\)\/.*header.*/\1/p' <<<"$out")
  s1=$(sed -n 's/^nix comments: .*— [0-9]* pointers, \([0-9]*\) shadow,.*/\1/p' <<<"$out")
  if [ $rc -eq 0 ] && [ "$h1" = "$h0" ] && [ "$s1" = "$((s0 + 8))" ]; then
    echo "ok   shadow prose counts as shadow alone — header unmoved, exemption holds"
  else
    echo "FAIL shadow tree: rc=$rc header $h0->$h1 shadow $s0->$s1 — wanted rc=0, header unmoved, shadow +8"; echo "$out" | tail -6; fail=1
  fi
  git -C "$tmp/wt" rm -q -f flake/fixture-probe.shadow.nix >/dev/null 2>&1
fi

# 9. The census failure is rc=2, never a silent pass: corrupt the census wiring
#    itself and the gate must refuse to judge, not wave the tree through. The
#    distinction matters — rc=1 means the tree is red, rc=2 means the
#    measurement is broken, and a pipeline treating 2 as red would send lanes
#    trimming prose to fix a broken evaluator.
printf '{{{\n' >>"$tmp/wt/flake/nix-comments.nix"
out=$(cd "$tmp/wt" && bash scripts/task/nix-comments.sh 2>&1); rc=$?
if [ $rc -eq 2 ] && grep -q 'the census did not evaluate' <<<"$out"; then
  echo "ok   a broken census exits 2, cannot-tell"
else
  echo "FAIL census tree: rc=$rc — expected 2 and the census failure named"; echo "$out" | tail -6; fail=1
fi
git -C "$tmp/wt" checkout -- flake/nix-comments.nix >/dev/null 2>&1

# 10. The current tree passes — which it can only do with the ceiling equal to
#     the measurement, so this case is also the ratchet's exactness.
if bash "$repo/scripts/task/nix-comments.sh" >/dev/null 2>&1; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live tree"; fail=1
fi

[ $fail -eq 0 ] && echo "nix-comments:test: all cases pass"
exit $fail
