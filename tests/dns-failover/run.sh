#!/usr/bin/env bash
# Fixture for checks:dns:failover — the duplicate-VIP failure it was built from.
#
# The gate's live half reads this host's own `ip` table and digs the real
# resolvers, so the 2026-11-29 state cannot be replayed without touching a
# running network. The gate takes that half as input instead: IP_ADDRS names a
# table in `ip -o -4 addr show` format, SKIP_CLIENT drops the client proof, and
# `nix`/`dig` come from this directory, so both runs are offline.
set -uo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)
gate="$root/scripts/task/dns-failover-check.sh"
fail=0

run() { # run <addrs-file> — leaves the exit status in rc and output in out
  out=$(mktemp)
  PATH="$here/bin:$PATH" IP_ADDRS="$1" SKIP_CLIENT=1 HOST=frieren \
    bash "$gate" >"$out" 2>&1
  rc=$?
}

run "$here/two-owners.txt"
if [ "$rc" -eq 1 ] &&
  grep -q "configured 2 times on this host" "$out" &&
  grep -q "enp1s0:192.168.3.50/32" "$out" &&
  grep -q "wlp2s0:192.168.3.50/24" "$out"; then
  echo "ok   two-owner state exits 1 and names both owners"
else
  echo "FAIL two-owner state: exited ${rc}, want 1 with both owners quoted" >&2
  sed 's/^/     /' "$out" >&2
  fail=1
fi

run "$here/single-owner.txt"
if [ "$rc" -eq 0 ] &&
  grep -q "configured once on this host" "$out" &&
  ! grep -q "duplicate address" "$out"; then
  echo "ok   single-owner state exits 0"
else
  echo "FAIL single-owner state: exited ${rc}, want 0 with no duplicate named" >&2
  sed 's/^/     /' "$out" >&2
  fail=1
fi

exit "$fail"
