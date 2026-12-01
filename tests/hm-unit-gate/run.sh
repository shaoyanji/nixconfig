#!/usr/bin/env bash
# Fail-first regression for scripts/task/hm-unit-gate.sh: the original
# vdirsyncer.service generated a multiline bash -c argument. Its closing quote
# was not balanced inside one systemd ExecStart line, so systemd-analyze
# reports a fatal unit error. The same fixture then installs the one-line shape
# and proves the verifier goes green.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
gate="$repo/scripts/task/hm-unit-gate.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
units="$tmp/units"
mkdir -p "$units"
shell_path=$(command -v bash)

cat >"$units/vdirsyncer.service" <<SERVICE
[Unit]
Description=vdirsyncer synchronization

[Service]
Type=oneshot
ExecStart=$shell_path -c '
  bin=/nonexistent/vdirsyncer
  if [ -e "\$bin" ]; then
    "\$bin" sync
  fi
'
SERVICE

cat >"$units/vdirsyncer.timer" <<'TIMER'
[Unit]
Description=vdirsyncer synchronization schedule

[Timer]
OnCalendar=*:0/15
TIMER

bad_out="$tmp/bad.out"
bash "$gate" --verify-dir "$units" >"$bad_out" 2>&1
bad_rc=$?

if [ "$bad_rc" -eq 0 ]; then
  echo "FAIL: seeded unbalanced-quote vdirsyncer.service unexpectedly passed" >&2
  cat "$bad_out" >&2
  exit 1
fi
if ! grep -q 'vdirsyncer.service' "$bad_out" || ! grep -Eqi 'Unbalanced quoting|fatal error|bad unit file setting' "$bad_out"; then
  echo "FAIL: seeded regression did not produce the expected systemd parse diagnostic" >&2
  cat "$bad_out" >&2
  exit 1
fi

echo "ok: seeded multiline vdirsyncer.service fails first (rc=$bad_rc)"

cat >"$units/vdirsyncer.service" <<SERVICE
[Unit]
Description=vdirsyncer synchronization

[Service]
Type=oneshot
ExecStart=$shell_path -c 'exit 0'
SERVICE

good_out="$tmp/good.out"
bash "$gate" --verify-dir "$units" >"$good_out" 2>&1
good_rc=$?

if [ "$good_rc" -ne 0 ]; then
  echo "FAIL: one-line vdirsyncer.service should pass after the fix" >&2
  cat "$good_out" >&2
  exit 1
fi
if grep -Eqi 'Unbalanced quoting|fatal error|bad unit file setting' "$good_out"; then
  echo "FAIL: fixed unit still carries a parse diagnostic" >&2
  cat "$good_out" >&2
  exit 1
fi

echo "ok: one-line vdirsyncer.service passes after the fix"

# --- host-kind resolution ---------------------------------------------------
# The gate used to spell nixosConfigurations.<host>.config.home-manager.users.<user>
# for every host, so `task checks:units:home HOST=lumi` died on "flake does not
# provide attribute": lumi is a standalone home config, not an embedded nixos one.
inventory="$tmp/inventory.toml"
cat >"$inventory" <<'TOML'
[hosts.frieren]
kind = "nixos"
arch = "x86_64-linux"

[hosts.cassini]
kind = "darwin"
arch = "aarch64-darwin"

[hosts.lumi]
kind = "home"
arch = "x86_64-linux"

[hosts.external-box]
kind = "external"
TOML

resolve() { bash "$gate" --inventory "$inventory" --print-attr "$1" 2>&1; }

expect_attr() { # label host expected [user]
  local label=$1 host=$2 want=$3 user=${4:-} got
  if [ -n "$user" ]; then
    got=$(bash "$gate" --inventory "$inventory" --user "$user" --print-attr "$host" 2>&1)
  else
    got=$(resolve "$host")
  fi
  if [ "$got" = "$want" ]; then
    echo "ok: $label"
  else
    echo "FAIL: $label" >&2
    echo "  want: $want" >&2
    echo "  got:  $got" >&2
    exit 1
  fi
}

expect_refused() { # label host
  local out rc
  out=$(resolve "$2")
  rc=$?
  if [ "$rc" -eq 2 ] && [ -n "$out" ]; then
    echo "ok: $1 (exit $rc)"
  else
    echo "FAIL: $1 expected exit 2 naming the host" >&2
    echo "  rc=$rc out=$out" >&2
    exit 1
  fi
}

expect_attr "an embedded nixos host resolves to its Home Manager user" frieren \
  '.?submodules=1#nixosConfigurations."frieren".config.home-manager.users."devji".home.activationPackage'
expect_attr "a darwin host resolves under darwinConfigurations" cassini \
  '.?submodules=1#darwinConfigurations."cassini".config.home-manager.users."devji".home.activationPackage'
expect_attr "a standalone home host resolves to its activation package" lumi \
  '.?submodules=1#homeConfigurations."lumi".activationPackage'
expect_attr "the resolved user is the one asked for" frieren \
  '.?submodules=1#nixosConfigurations."frieren".config.home-manager.users."alice".home.activationPackage' alice
expect_refused "an unknown host is refused" ghost
expect_refused "a kind with no Home Manager generation is refused" external-box

echo "PASS hm-unit-gate regression"
