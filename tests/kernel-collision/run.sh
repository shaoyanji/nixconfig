#!/usr/bin/env bash
# Regression fixture for checks:kernel:collision
# (scripts/task/kernel-collision-check.sh).
#
# A gate that cannot fail is no gate, so the failing input is a real past
# tree, not a retype: b8d2011 is `45dde4c9^`, where base-node.nix held
# `mkOverride 1500` — a tie with the option default in
# nixos/modules/system/boot/kernel.nix (also 1500). On that tree every
# baseline host without its own override failed eval; eisen was the one
# documented broken until 2026-10-19 [[AGENTS.nix#dormant-host-gates]].
# minyx shares the same tree but stays green — raspberry-pi/3's mkDefault
# (1000) wins outright, no tie — so the pair proves the gate flags only the
# collision, not a weaker definition.
#
# The tree is seeded, not fetched. Asking for that commit by `REV=` made nix
# follow the lock's `modules/secrets` submodule input to git+ssh, and this host
# runs no unattended ssh, so the case died as "cannot resolve" while the rev
# itself was present and resolvable (2026-11-28). A clone of HEAD with the
# one line restored carries the same collision and dials nothing; `ROOT=`
# evaluates it by `path:`.
#
# Exit: 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd -P)"
. "$repo/tests/lib/fixture-tree.sh"
cd "$repo" || exit 2

gate="$repo/scripts/task/kernel-collision-check.sh"
[ -f "$gate" ] || { echo "fixture: $gate missing" >&2; exit 2; }
command -v nix >/dev/null || { echo "fixture: no nix" >&2; exit 2; }

# Same floor as the gate: the fixture evals host configurations, which a
# sub-2 GiB machine cannot hold. The logic coverage is machine-independent —
# it runs where the eval fits — so a small host skips loudly.
mem_total_kb=$(awk '/^MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
if [ "${mem_total_kb:-0}" -lt 2097152 ] && [ "${KERNEL_COLLISION_FORCE:-0}" != 1 ]; then
  echo "kernel-collision:test: SKIP — $((mem_total_kb / 1024)) MiB cannot hold a host eval; coverage runs on hosts that can"
  exit 0
fi

PRE=b8d201144ab35c52f29fd90f9f912fbeab45960c # 45dde4c9^, mkOverride 1500
fail=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. The pre-fix tree: eisen must collide, minyx must not. HEAD's clone with
# the historic line back, plus the submodule content a path eval needs — a
# checkout leaves gitlinks empty, so the two submodules are copied in.
fixture_tree "$tmp/wt" HEAD ||
  { echo "fixture: cannot materialise the tree" >&2; exit 2; }
for sub in modules/secrets projects/neocities-dragoncourt; do
  [ -d "$repo/$sub" ] || continue
  mkdir -p "$tmp/wt/$(dirname "$sub")"
  cp -a "$repo/$sub" "$tmp/wt/$sub"
done
sed -i 's/lib\.mkOverride 1200 pkgs\.linuxPackages_latest/lib.mkOverride 1500 pkgs.linuxPackages_latest/' \
  "$tmp/wt/modules/profiles/base-node.nix"
grep -q 'mkOverride 1500' "$tmp/wt/modules/profiles/base-node.nix" || {
  echo "fixture: the historic mkOverride 1500 was not seeded" >&2
  exit 2
}
out=$(ROOT="$tmp/wt" PAR=1 HOSTS="eisen minyx" bash "$gate" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'COLLIDE eisen' <<<"$out" &&
   grep -q 'base-node.nix' <<<"$out" && ! grep -q 'COLLIDE minyx' <<<"$out" ; then
  echo "ok   seeded $PRE tree: eisen COLLIDE (base-node vs option default), minyx clean"
else
  echo "FAIL seeded tree: rc=$rc — expected eisen-only collision"; echo "$out" | tail -8
  fail=1
fi

# 2. The same pair at HEAD is clean.
if HOSTS="eisen minyx" bash "$gate" >/dev/null 2>&1; then
  echo "ok   HEAD: eisen + minyx clean"
else
  echo "FAIL HEAD: gate refused the live tree"; fail=1
fi

[ $fail -eq 0 ] && echo "kernel-collision:test: all cases pass"
exit $fail
