#!/usr/bin/env bash
# Regression fixture for scripts/task/pending-files-check.sh.
#
# The real past mistake (2026-12-02): a foreign untracked file sat in the main
# checkout for hours while checks:quick ran green — no gate in the sweep read
# the working tree. The fixture reproduces exactly that tree and requires red:
#
#   1. clean clone           — the gate passes (a gate red on a clean mirror
#                              would be noise, not hygiene);
#   2. foreign untracked file — THE INCIDENT: must go red and name the path;
#   3. modified tracked file  — residue of the other shape: must go red too;
#   4. staged-not-committed   — staged bytes are pending, must go red.
#
# A gate that always exits 0 passes case 1 and fails 2-4, so the fixture
# discriminates by construction — no separate blind-control needed.
#
# Offline: a clone of HEAD, no eval, no network.
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
command -v git >/dev/null || { echo "fixture: no git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD || { echo "fixture: cannot materialise the tree" >&2; exit 2; }
wt="$tmp/wt"
# Judge the copy the author is editing, not the one HEAD carries — and commit
# it inside the throwaway clone: an uncommitted script would itself be the
# residue the gate detects, and the clean-control case could never pass.
cp "$repo/scripts/task/pending-files-check.sh" "$wt/scripts/task/pending-files-check.sh"
git -C "$wt" -c user.name=fixture -c user.email=fixture@localhost add scripts/task/pending-files-check.sh >/dev/null 2>&1
git -C "$wt" -c user.name=fixture -c user.email=fixture@localhost commit -qm "fixture: carry the gate" 2>/dev/null

fails=0
ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fails=$((fails + 1)); }

run_gate() { # rc in GATE_RC, output in $tmp/gate.out
  ( cd "$wt" && bash scripts/task/pending-files-check.sh ) >"$tmp/gate.out" 2>&1
  GATE_RC=$?
}

# 1 — clean mirror passes
run_gate
if [ "$GATE_RC" -eq 0 ]; then ok "clean clone passes"; else bad "clean clone: rc $GATE_RC, wanted 0"; fi

# 2 — the incident: foreign untracked file must go red and be named
echo "foreign bytes no lane owns" > "$wt/scripts/task/docs-build.sh.foreign"
mkdir -p "$wt/scripts/task" && cp "$wt/scripts/task/docs-build.sh.foreign" "$wt/scripts/task/foreign-pending.sh" 2>/dev/null || true
rm -f "$wt/scripts/task/docs-build.sh.foreign"
run_gate
if [ "$GATE_RC" -eq 1 ] && grep -q 'foreign-pending.sh' "$tmp/gate.out"; then
  ok "foreign untracked file: red, path named"
else
  bad "foreign untracked file: rc $GATE_RC, wanted 1 naming the path"
fi
rm -f "$wt/scripts/task/foreign-pending.sh"

# 3 — a modified tracked file must go red
printf '\n# residue\n' >> "$wt/flake.nix"
run_gate
if [ "$GATE_RC" -eq 1 ] && grep -q 'flake.nix' "$tmp/gate.out"; then
  ok "modified tracked file: red, path named"
else
  bad "modified tracked file: rc $GATE_RC, wanted 1 naming the path"
fi
git -C "$wt" checkout -q -- flake.nix

# 4 — staged-but-uncommitted must go red
echo x > "$wt/staged-residue.txt"
git -C "$wt" add staged-residue.txt
run_gate
if [ "$GATE_RC" -eq 1 ] && grep -q 'staged-residue.txt' "$tmp/gate.out"; then
  ok "staged-not-committed: red, path named"
else
  bad "staged-not-committed: rc $GATE_RC, wanted 1 naming the path"
fi

if [ "$fails" -gt 0 ]; then
  echo "pending-files fixture: $fails case(s) regressed" >&2
  exit 1
fi
echo "pending-files fixture: clean passes, every residue shape goes red and names its path"
exit 0
