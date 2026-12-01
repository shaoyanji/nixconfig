#!/usr/bin/env bash
# Regression fixture for scripts/task/unit-gate.sh: system units are a NixOS
# shape, so a standalone home host must not evaluate nixosConfigurations at all,
# while a nixos host still evaluates the quoted attribute and verifies its units.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
gate="$repo/scripts/task/unit-gate.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/bin"
mkdir -p "$bin"

inventory="$tmp/inventory.toml"
cat >"$inventory" <<'TOML'
[hosts."nix-host"]
kind = "nixos"

[hosts.homehost]
kind = "home"

[hosts.darwinhost]
kind = "darwin"

[hosts.externalbox]
kind = "external"
TOML

nix_log="$tmp/nix.log"
systemd_log="$tmp/systemd.log"

cat >"$bin/nix" <<'SH'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$*" >>"${UNIT_GATE_NIX_LOG:?}"
args="$*"
if [[ "$args" == *nixosConfigurations.\"nix-host\".config.systemd.units* ]]; then
  printf '%s\n' '{"demo.service":"[Unit]\nDescription=Demo\n\n[Service]\nExecStart=/bin/true\n"}'
  exit 0
fi
echo "fake nix: unexpected args: $args" >&2
exit 1
SH
chmod +x "$bin/nix"

cat >"$bin/systemd-analyze" <<'SH'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$*" >>"${UNIT_GATE_SYSTEMD_LOG:?}"
exit 0
SH
chmod +x "$bin/systemd-analyze"

run_gate() { # HOST OUT
  : >"$nix_log"
  : >"$systemd_log"
  UNIT_GATE_INVENTORY="$inventory" \
  UNIT_GATE_NIX_LOG="$nix_log" \
  UNIT_GATE_SYSTEMD_LOG="$systemd_log" \
  PATH="$bin:$PATH" \
  HOST="$1" EVAL_TIMEOUT=5 \
    bash "$gate" >"$2" 2>&1
  return $?
}

fail() { # LABEL OUT [DETAIL]
  echo "FAIL: $1" >&2
  [ -z "${3:-}" ] || echo "  $3" >&2
  sed -n '1,80p' "$2" >&2
  exit 1
}

# A standalone home host is an explicit not-applicable pass and never asks nix
# for the NixOS-only attribute.
out="$tmp/home.out"
run_gate homehost "$out"
rc=$?
[ "$rc" -eq 0 ] || fail "home host should exit 0" "$out" "rc=$rc"
grep -q 'kind=home' "$out" || fail "home host should be reported as kind=home" "$out"
[ ! -s "$nix_log" ] || fail "home host must not evaluate nixosConfigurations" "$out" "nix log: $(cat "$nix_log")"
echo "ok: standalone home host skips without a nixos eval"

# Darwin is likewise not a systemd host.
out="$tmp/darwin.out"
run_gate darwinhost "$out"
rc=$?
[ "$rc" -eq 0 ] || fail "darwin host should exit 0" "$out" "rc=$rc"
grep -q 'kind=darwin' "$out" || fail "darwin host should be reported as kind=darwin" "$out"
[ ! -s "$nix_log" ] || fail "darwin host must not evaluate nixosConfigurations" "$out" "nix log: $(cat "$nix_log")"
echo "ok: darwin host skips without a nixos eval"

# A kind outside the gate's semantics is a refusal, not a pass.
out="$tmp/external.out"
run_gate externalbox "$out"
rc=$?
[ "$rc" -eq 2 ] || fail "unsupported kind should exit 2" "$out" "rc=$rc"
grep -q "unsupported kind 'external'" "$out" || fail "unsupported kind should be named" "$out"
[ ! -s "$nix_log" ] || fail "unsupported kind must not evaluate nixosConfigurations" "$out" "nix log: $(cat "$nix_log")"
echo "ok: unsupported kind refuses before eval"

# NixOS keeps the original proof, including quoting for a hyphenated host.
out="$tmp/nixos.out"
run_gate nix-host "$out"
rc=$?
[ "$rc" -eq 0 ] || fail "nixos host should verify its seeded unit" "$out" "rc=$rc"
grep -q 'nix-host — 1 unit(s) verified' "$out" || fail "nixos host should report one verified unit" "$out"
grep -q 'nixosConfigurations\."nix-host"\.config\.systemd\.units' "$nix_log" || \
  fail "nixos host should evaluate the quoted system-unit attribute" "$out" "nix log: $(cat "$nix_log")"
grep -q '^verify ' "$systemd_log" || fail "systemd-analyze verify was not invoked" "$out" "systemd log: $(cat "$systemd_log")"
echo "ok: nixos host evaluates the quoted attribute and verifies units"

echo "PASS unit-gate regression"
