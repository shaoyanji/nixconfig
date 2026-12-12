#!/usr/bin/env bash
# Regression fixture for scripts/task/home-agents-plane-check.sh.
#
# A temporary store exercises direct and Home Manager links without Nix.
#
# Exit: 0 every case behaves, 1 a case did not.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$here/../../scripts/task/home-agents-plane-check.sh"
[ -f "$check" ] || { echo "fixture: $check missing" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

store="$tmp/store"
mkdir -p "$store/home-manager-files"
declared="$store/aaaadeclared-AGENTS-delphi.md"
stale="$store/bbbbstale-AGENTS-delphi.md"
touch "$declared" "$stale"

case_() { # name plane want_rc needle
  local name="$1" plane="$2" want="$3" needle="$4" out rc
  out="$(NIX_STORE_DIR="$store" PLANE="$plane" DECLARED="$declared" HOST=delphi bash "$check" 2>&1)"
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

ln -s "$declared" "$store/home-manager-files/AGENTS.md"
ln -s "$store/home-manager-files/AGENTS.md" "$tmp/activated.md"
case_ "Home Manager link passes" "$tmp/activated.md" 0 "declared artifact" || fail=1

printf '# hand-made\n' > "$tmp/handmade.md"
case_ "a hand-made copy fails" "$tmp/handmade.md" 1 "hand-made" || fail=1

ln -s "$stale" "$tmp/stale/AGENTS.md"
case_ "a stale link fails" "$tmp/stale/AGENTS.md" 1 "the flake declares" || fail=1

rm "$declared"
case_ "a dangling declared link fails" "$tmp/good/AGENTS.md" 1 "missing or unreadable" || fail=1
case_ "a dangling second hop fails" "$tmp/activated.md" 1 "missing or unreadable" || fail=1

exit "$fail"
