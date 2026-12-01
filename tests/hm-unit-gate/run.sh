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
echo "PASS hm-unit-gate regression"
