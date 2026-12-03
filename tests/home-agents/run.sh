#!/usr/bin/env bash
# Regression fixture for scripts/task/home-agents-plane-check.sh.
#
# Four temp planes, each with DECLARED set so no nix runs: absent is skipped,
# the declared store link passes, a hand-made copy fails, and a link to an older
# artifact fails — the two shapes a hand-edited ~/AGENTS.md ships as.
#
# Exit: 0 every case behaves, 1 a case did not.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$here/../../scripts/task/home-agents-plane-check.sh"
[ -f "$check" ] || { echo "fixture: $check missing" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

declared="/nix/store/aaaadeclared-AGENTS-delphi.md"
stale="/nix/store/bbbbstale-AGENTS-delphi.md"

case_() { # name plane want_rc needle
  local name="$1" plane="$2" want="$3" needle="$4" out rc
  out="$(PLANE="$plane" DECLARED="$declared" HOST=delphi bash "$check" 2>&1)"
  rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "FAIL $name: want rc=$want got rc=$rc" >&2
    echo "$out" >&2
    return 1
  elif [ -n "$needle" ] && ! grep -q "$needle" <<<"$out"; then
    echo "FAIL $name: rc=$rc but output lacks '$needle'" >&2
    echo "$out" >&2
    return 1
  else
    echo "ok   $name"
    return 0
  fi
}

fail=0
case_ "absent plane is skipped" "$tmp/none/AGENTS.md" 0 "absent" || fail=1

mkdir -p "$tmp/good" "$tmp/stale"
ln -s "$declared" "$tmp/good/AGENTS.md"
case_ "declared store link passes" "$tmp/good/AGENTS.md" 0 "declared artifact" || fail=1

printf '# hand-made\n' > "$tmp/handmade.md"
case_ "a hand-made copy fails" "$tmp/handmade.md" 1 "hand-made" || fail=1

ln -s "$stale" "$tmp/stale/AGENTS.md"
case_ "a stale link fails" "$tmp/stale/AGENTS.md" 1 "the flake declares" || fail=1

exit "$fail"
