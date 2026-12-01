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

echo "ok: seeded multiline vdirsyncer.service fails generated mode first (rc=$bad_rc)"

live_bad_out="$tmp/live-bad.out"
bash "$gate" --live "$units" >"$live_bad_out" 2>&1
live_bad_rc=$?
if [ "$live_bad_rc" -eq 0 ] || ! grep -q 'hm-unit-gate\[live\]' "$live_bad_out"; then
  echo "FAIL: stale multiline unit must fail in live mode" >&2; cat "$live_bad_out" >&2; exit 1
fi
echo "ok: the same stale multiline unit fails live mode (rc=$live_bad_rc)"

# Model the incident exactly: the installed live unit is still the stale
# multiline one while the freshly generated unit already carries the one-line
# fix. Generated mode must be green at the same time live mode is red.
generated="$tmp/generated-units"
mkdir -p "$generated"
cp "$units/vdirsyncer.timer" "$generated/vdirsyncer.timer"
cat >"$generated/vdirsyncer.service" <<SERVICE
[Unit]
Description=vdirsyncer synchronization

[Service]
Type=oneshot
ExecStart=$shell_path -c 'exit 0'
SERVICE
split_out="$tmp/split.out"
bash "$gate" --verify-dir "$generated" >"$split_out" 2>&1
split_rc=$?
split_live_out="$tmp/split-live.out"
bash "$gate" --live "$units" >"$split_live_out" 2>&1
split_live_rc=$?
if [ "$split_rc" -ne 0 ] || [ "$split_live_rc" -eq 0 ]; then
  echo "FAIL: generated fixed unit and stale live unit must diverge (generated rc=$split_rc live rc=$split_live_rc)" >&2
  cat "$split_out" "$split_live_out" >&2
  exit 1
fi
echo "ok: fixed generated unit passes while stale live unit fails (generated rc=$split_rc, live rc=$split_live_rc)"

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

echo "ok: one-line vdirsyncer.service passes generated mode after the fix"
live_good_out="$tmp/live-good.out"
bash "$gate" --live "$units" >"$live_good_out" 2>&1 || { echo "FAIL: fixed unit should pass live mode" >&2; cat "$live_good_out" >&2; exit 1; }
echo "ok: one-line vdirsyncer.service passes live mode after the fix"

# Live mode copies each installed unit so an unrelated bad sibling cannot contaminate
# it, but a declared activated dependency still has to be copied with it. Otherwise
# systemd-analyze reports a false missing unit, exactly the lumi-memory-sync ->
# lumi-vault-sync warning.
dep_units="$tmp/dependency-units"
mkdir -p "$dep_units"
cat >"$dep_units/lumi-vault-sync.service" <<SERVICE
[Unit]
Description=vault dependency

[Service]
Type=oneshot
ExecStart=$shell_path -c 'exit 0'
SERVICE
cat >"$dep_units/lumi-memory-sync.service" <<SERVICE
[Unit]
Description=memory sync
Requires=lumi-vault-sync.service
After=lumi-vault-sync.service

[Service]
Type=oneshot
ExecStart=$shell_path -c 'exit 0'
SERVICE
dep_out="$tmp/dependency.out"
bash "$gate" --live "$dep_units" >"$dep_out" 2>&1
dep_rc=$?
if [ "$dep_rc" -ne 0 ]; then
  echo "FAIL: an installed dependency closure should pass live mode" >&2
  cat "$dep_out" >&2
  exit 1
fi
if grep -q 'Unit lumi-vault-sync.service not found' "$dep_out" || grep -q '^WARN lumi-memory-sync.service' "$dep_out"; then
  echo "FAIL: live mode falsely isolated a declared dependency" >&2
  cat "$dep_out" >&2
  exit 1
fi
echo "ok: live mode resolves an activated dependency without a false warning"

# `--live` with no DIR is the operator form: it reads the caller's default
# XDG user-unit directory. Keep that hermetic by giving it a temporary HOME.
default_home="$tmp/default-home"
mkdir -p "$default_home/.config/systemd/user"
cp "$units/vdirsyncer.service" "$units/vdirsyncer.timer" "$default_home/.config/systemd/user/"
default_out="$tmp/default.out"
env -u XDG_CONFIG_HOME HOME="$default_home" bash "$gate" --live >"$default_out" 2>&1 || {
  echo "FAIL: bare --live should parse the default user-unit directory" >&2
  cat "$default_out" >&2
  exit 1
}
grep -q 'hm-unit-gate\[live\]' "$default_out" || {
  echo "FAIL: bare --live did not use live mode" >&2
  cat "$default_out" >&2
  exit 1
}
echo "ok: bare --live reads the default user-unit directory"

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

# --- --live-if-host: only the owning machine may be probed -------------------
# checks:host passes its HOST here, and a remote host must skip rather than read
# the caller's own units and report them as that host's state. The owning host
# must still go red on a stale unit, and the identity is the inventory `hostname`
# (vera -> vera-elven-goddess), not the key. HM_UNIT_LOCAL_HOST stands in for
# `uname -n` so this stays hermetic.
cat >"$inventory" <<'TOML'
[hosts.frieren]
kind = "nixos"
arch = "x86_64-linux"

[hosts.vera]
kind = "nixos"
arch = "x86_64-linux"
hostname = "vera-elven-goddess"
TOML

stale_home="$tmp/stale-home"
mkdir -p "$stale_home/systemd/user"
cat >"$stale_home/systemd/user/vdirsyncer.service" <<SERVICE
[Unit]
Description=vdirsyncer synchronization

[Service]
Type=oneshot
ExecStart=$shell_path -c '
  bin=/nonexistent/vdirsyncer
'
SERVICE
cp "$units/vdirsyncer.timer" "$stale_home/systemd/user/vdirsyncer.timer"

remote_out=$(HM_UNIT_LOCAL_HOST=frieren XDG_CONFIG_HOME="$stale_home" bash "$gate" --inventory "$inventory" --live-if-host vera 2>&1)
remote_rc=$?
case "$remote_out" in
  *SKIP*vera*) [ "$remote_rc" -eq 0 ] || { echo "FAIL: remote host must skip, rc=$remote_rc" >&2; echo "$remote_out" >&2; exit 1; } ;;
  *) echo "FAIL: --live-if-host vera from frieren did not skip" >&2; echo "$remote_out" >&2; exit 1 ;;
esac
echo "ok: --live-if-host skips a host that is not this machine (rc=$remote_rc)"

local_out=$(HM_UNIT_LOCAL_HOST=frieren XDG_CONFIG_HOME="$stale_home" bash "$gate" --inventory "$inventory" --live-if-host frieren 2>&1)
local_rc=$?
if [ "$local_rc" -ne 1 ] || ! echo "$local_out" | grep -q 'hm-unit-gate\[live\]'; then
  echo "FAIL: --live-if-host must probe the owning machine (rc=$local_rc)" >&2
  echo "$local_out" >&2
  exit 1
fi
echo "ok: --live-if-host probes the owning machine and stays red on the stale unit (rc=$local_rc)"

mapped_rc=$(HM_UNIT_LOCAL_HOST=vera-elven-goddess XDG_CONFIG_HOME="$stale_home" bash "$gate" --inventory "$inventory" --live-if-host vera >/dev/null 2>&1; echo $?)
if [ "$mapped_rc" -ne 1 ]; then
  echo "FAIL: --live-if-host must match the inventory hostname (vera-elven-goddess), got rc=$mapped_rc" >&2
  exit 1
fi
echo "ok: --live-if-host matches the inventory hostname, not just the key"

absent_rc=$(HM_UNIT_LOCAL_HOST=frieren XDG_CONFIG_HOME="$tmp/absent-xdg" bash "$gate" --inventory "$inventory" --live-if-host frieren >/dev/null 2>&1; echo $?)
if [ "$absent_rc" -ne 0 ]; then
  echo "FAIL: a machine with no activated units must skip, got rc=$absent_rc" >&2
  exit 1
fi
echo "ok: --live-if-host skips a machine with no activated unit directory"

echo "PASS hm-unit-gate regression"
