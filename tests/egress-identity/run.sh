#!/usr/bin/env bash
# Regression fixture for `task checks:egress:identity` — the gate must refuse
# the note's own pre-correction text and accept the corrected one.
#
# Cases: past note (real drift) fails naming the address; the AS-only note
# passes; the live AGENTS.nix passes; a file without the note cannot evaluate;
# an address in the body after a nested `refs` block fails (the live note's
# shape, and the truncation this fixture was written to catch); the exempt
# addresses pass together; one address just outside the tailnet CIDR and one
# just outside RFC1918 each fail; a rotation record passes while a third
# address beside it still fails; a path that does not exist cannot evaluate.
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

# The live note's shape: `refs` closes before the body, which is where an
# address is ever written. An extraction that stops at the first `};` misses it.
out="$(bash "$gate" "$here/refs-then-body.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '79\.215\.107\.59' &&
  printf '%s' "$out" | grep -q '93\.127\.139\.146'; then
  echo "ok   body after a nested refs block scanned, both addresses named, exit 1"
else
  echo "FAIL refs-then-body: rc=$rc — expected exit 1 naming both body addresses"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# Every exemption together: loopback, both RFC1918 blocks, the tailnet CIDR,
# and the wildcard.
cat >"$tmp/exempt.nix" <<'NIX'
{
  egress-architecture = {
    body = ''
      Render door on 127.0.0.1:3002; LANs 10.1.1.1 and 192.168.1.5; RFC1918 top
      172.31.255.1; tailnet top 100.127.255.1; wildcard 0.0.0.0.
    '';
  };
}
NIX
out="$(bash "$gate" "$tmp/exempt.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   loopback, RFC1918, tailnet and wildcard all exempt, exit 0"
else
  echo "FAIL exemptions: rc=$rc — expected exit 0"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# One address past the tailnet CIDR is a public address.
printf '{\n  egress-architecture = {\n    body = '\''\n      exit 100.128.0.1\n    '\'';\n  };\n}\n' >"$tmp/tailnet-edge.nix"
out="$(bash "$gate" "$tmp/tailnet-edge.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '100\.128\.0\.1'; then
  echo "ok   100.128.0.1 outside the tailnet CIDR refused, exit 1"
else
  echo "FAIL tailnet edge: rc=$rc — expected exit 1 naming 100.128.0.1"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# ...and one past RFC1918 is public too.
printf '{\n  egress-architecture = {\n    body = '\''\n      exit 172.32.0.1\n    '\'';\n  };\n}\n' >"$tmp/rfc1918-edge.nix"
out="$(bash "$gate" "$tmp/rfc1918-edge.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '172\.32\.0\.1'; then
  echo "ok   172.32.0.1 outside RFC1918 refused, exit 1"
else
  echo "FAIL RFC1918 edge: rc=$rc — expected exit 1 naming 172.32.0.1"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# A rotation record is what the gate's own HINT asks for instead of a pin.
printf '{\n  egress-architecture = {\n    body = '\''\n      frieren AS3320, a lease that moved 79.215.107.59 -> 93.217.87.153 in a day.\n    '\'';\n  };\n}\n' >"$tmp/rotation.nix"
out="$(bash "$gate" "$tmp/rotation.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   a rotation record accepted, exit 0"
else
  echo "FAIL rotation record: rc=$rc — expected exit 0"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# ...but only the pair: a third address beside it is still a pin.
printf '{\n  egress-architecture = {\n    body = '\''\n      moved 79.215.107.59 -> 93.217.87.153, and local is 92.5.115.103.\n    '\'';\n  };\n}\n' >"$tmp/rotation-plus.nix"
out="$(bash "$gate" "$tmp/rotation-plus.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep 'OVER' | grep -q '92\.5\.115\.103' &&
  ! printf '%s' "$out" | grep 'OVER' | grep -q '79\.215\.107\.59'; then
  echo "ok   address beside a rotation record refused, only it named, exit 1"
else
  echo "FAIL rotation plus pin: rc=$rc — expected exit 1 naming only 92.5.115.103"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

# Nothing to read at all.
out="$(bash "$gate" "$tmp/absent.nix" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "ok   a path that does not exist cannot evaluate, exit 2"
else
  echo "FAIL missing file: rc=$rc — expected exit 2"
  printf '%s\n' "$out" | tail -6
  fail=1
fi

exit "$fail"
