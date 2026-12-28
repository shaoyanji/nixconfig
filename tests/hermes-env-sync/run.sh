#!/usr/bin/env bash
# Regression fixture for the A2A_PEER_TOKENS composition in scripts/task/hermes-env-sync.sh.
#
# What it pins:
#   * with A2A_TRUSTED_PEERS=frieren the derived A2A_PEER_TOKENS names frieren only
#     and carries no hoody-twin entry and no hoody token (the inbound hardening);
#   * with hoody-twin in A2A_TRUSTED_PEERS the hoody token is added again;
#   * the outbound alias A2A_PEER_TOKEN is derived in both cases.
#
# Runs the real script against a fake HOME and RENDERED/TARGET/LOCAL overrides.
# Tokens are dummy strings. Needs nothing but bash and coreutils.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/hermes-env-sync.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home/.hermes"

run_sync() { # trusted-peers value
  printf 'A2A_TRUSTED_PEERS=%s\nA2A_PAIR_TOKEN_FRIEREN_DELPHI=fdtok\nA2A_PAIR_TOKEN_HOODY=hoodytok\n' "$1" >"$work/rendered.env"
  rm -f "$work/target.env" "$work/local.env"
  HOME="$work/home" RENDERED="$work/rendered.env" TARGET="$work/target.env" LOCAL="$work/local.env" \
    timeout 60 bash "$script" >"$work/out" 2>"$work/err"
  rc=$?
}

run_sync "frieren"
[ "$rc" -eq 0 ] || { echo "fixture: sync rc=$rc" >&2; cat "$work/err" >&2; exit 2; }
line=$(grep '^A2A_PEER_TOKENS=' "$work/target.env" || true)
[ "$line" = "A2A_PEER_TOKENS=frieren:fdtok" ] && ok "frieren only: peer tokens name frieren alone" || bad "frieren only: got '${line%%=*}' value shape wrong"
grep -E '^A2A_PEER_TOKENS?=' "$work/target.env" | grep -qE 'hoody' && bad "frieren only: hoody leaked into peer tokens" || ok "frieren only: no hoody-twin entry"
grep -qx 'A2A_PEER_TOKEN=fdtok' "$work/target.env" && ok "frieren only: outbound alias derived" || bad "frieren only: A2A_PEER_TOKEN missing"

run_sync "delphi"
line=$(grep '^A2A_PEER_TOKENS=' "$work/target.env" || true)
[ "$line" = "A2A_PEER_TOKENS=delphi:fdtok" ] && ok "delphi only: peer tokens name delphi alone" || bad "delphi only: wrong composition"

run_sync "frieren,hoody-twin"
line=$(grep '^A2A_PEER_TOKENS=' "$work/target.env" || true)
[ "$line" = "A2A_PEER_TOKENS=frieren:fdtok,hoody-twin:hoodytok" ] && ok "with hoody-twin: hoody token composed" || bad "with hoody-twin: wrong composition"

hosts_ok=1
grep -qE 'peerName = "frieren";' "$repo/hosts/delphi/configuration.nix" || hosts_ok=0
grep -qE 'peerName = "delphi";' "$repo/hosts/frieren/configuration.nix" || hosts_ok=0
grep -hE 'peerName = ' "$repo/hosts/delphi/configuration.nix" "$repo/hosts/frieren/configuration.nix" | grep -q hoody && hosts_ok=0
[ "$hosts_ok" = 1 ] && ok "hosts: peerName is the pair partner only" || bad "hosts: peerName regressed or names hoody-twin"

[ "$fail" -eq 0 ] && echo "all cases pass"
exit "$fail"
