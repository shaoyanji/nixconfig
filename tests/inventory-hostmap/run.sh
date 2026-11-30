#!/usr/bin/env bash
# Regression fixture for `checks:inventory:hostmap`
# (scripts/task/inventory-hostmap.sh).
#
# The class the gate exists for is on record: `fcaae9aa` registered diogenes by
# copying bitlockerpremium's `lan_ip`, so 192.168.3.29 named two hosts while
# modules/profiles/base-node.nix assigns it to diogenes alone. Each field is
# exercised on a temp map through the gate's `--inventory` seam — a LAN IP, a
# tailnet name and a tailnet IP claimed twice must each fail naming every
# claimant — and so are the passes it must not manufacture: distinct hosts, two
# hosts that simply have no `lan_ip`, a map with no hosts table at all, and the
# live inventory.toml. A malformed file is cannot-tell, not a pass. The old map
# itself is replayed from the seed commit when that history is present, so the
# original mistake is covered without a copy of it drifting in this fixture.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/inventory-hostmap.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail=0
cases=0
run() { # name want_rc needle   (TOML on stdin)
  local name="$1" want="$2" needle="$3" file out rc
  cases=$((cases + 1))
  file="$tmp/case${cases}.toml"
  cat >"$file"
  out="$(bash "$gate" --inventory "$file" 2>&1)"
  rc=$?
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$out"; then
    echo "FAIL ${name}: output lacks '${needle}'"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

# --- the three fields, each claimed twice -----------------------------------

run "a LAN IP two hosts claim fails" 1 "bitlockerpremium, diogenes" <<'EOF'
[hosts.bitlockerpremium.network]
lan_ip = "192.168.3.29"

[hosts.diogenes.network]
lan_ip = "192.168.3.29"
EOF

run "a tailnet name two hosts claim fails" 1 "names 2 hosts" <<'EOF'
[hosts.delphi.network]
tailscale_hostname = "delphi"

[hosts.eisen.network]
tailscale_hostname = "delphi"
EOF

run "a tailnet IP two hosts claim fails" 1 "tailscale_ip 100.81.170.87 names 2 hosts" <<'EOF'
[hosts.bitlockerpremium.network]
tailscale_ip = "100.81.170.87"

[hosts.lumi.network]
tailscale_ip = "100.81.170.87"
EOF

# --- the passes it must not manufacture -------------------------------------

run "distinct addresses pass" 0 "PASS 2 hosts" <<'EOF'
[hosts.frieren.network]
lan_ip = "192.168.3.25"
tailscale_hostname = "frieren"

[hosts.diogenes.network]
lan_ip = "192.168.3.29"
tailscale_hostname = "diogenes"
EOF

run "two hosts without a lan_ip pass" 0 "PASS 2 hosts" <<'EOF'
[hosts.bitlockerpremium.network]
tailscale = true

[hosts.serv00.network]
tailscale = false
EOF

run "a map with no hosts table passes" 0 "PASS 0 hosts" <<'EOF'
[metadata]
title = "empty"
EOF

run "a malformed map is cannot-tell" 2 "CANNOT TELL" <<'EOF'
[hosts.frieren.network
lan_ip = "192.168.3.25"
EOF

# --- the recorded mistake and the live tree ---------------------------------

# `fcaae9aa` is the commit that introduced the duplicate. Its blob is the exact
# old map, so the gate is judged against the mistake rather than a paraphrase;
# a shallow clone without that object simply skips this case.
if git -C "$repo" cat-file -e fcaae9aa:inventory.toml 2>/dev/null; then
  cases=$((cases + 1))
  git -C "$repo" show fcaae9aa:inventory.toml >"$tmp/seed.toml" 2>/dev/null
  out="$(bash "$gate" --inventory "$tmp/seed.toml" 2>&1)"
  rc=$?
  if [ "$rc" = 1 ] && grep -qF "192.168.3.29 names 2 hosts: bitlockerpremium, diogenes" <<<"$out"; then
    echo "ok   the fcaae9aa map fails naming both claimants (exit 1)"
  else
    echo "FAIL the fcaae9aa map: exit ${rc}, want 1 naming both claimants"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
  fi
else
  echo "skip the fcaae9aa map: history for that commit is absent"
fi

out="$(bash "$gate" 2>&1)"
rc=$?
if [ "$rc" = 0 ]; then
  echo "ok   the live inventory.toml passes (exit 0)"
else
  echo "FAIL the live inventory.toml: exit ${rc}"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
fi

echo "inventory-hostmap fixture: ${cases} cases"
[ "$fail" -eq 0 ] || exit 1
