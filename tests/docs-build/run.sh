#!/usr/bin/env bash
# Regression fixture for scripts/task/docs-build.sh — the named failure codes.
#
# `task docs:build` was a bare `nix build`, so a host without build capacity
# failed with nix's own line and go-task flattened everything to 201: a number
# with no subject. The script now names the failure — 2 no build capacity,
# 3 watchdog or bound, 4 any other nix error — and this fixture proves the
# naming survives by feeding the script a stubbed `nix` for each shape:
#
#   1. capacity   — stub prints the max-jobs refusal: exit 2 + its message
#   2. bound      — stub sleeps past DOCS_BUILD_TIMEOUT: exit 3 + its message
#   3. nix error  — stub dies with an unrelated error: exit 4 + its message
#   4. success    — stub prints a store path: exit 0
#   5. bare form  — the old one-line `nix build` wrapper fed the capacity
#                   failure must NOT produce a named code or message: this is
#                   the proof the gate fails when the script is reverted.
#
# Offline: the stub is the only nix that runs; no eval, no store, no network.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. "$repo/tests/lib/fixture-tree.sh"
command -v git >/dev/null || { echo "fixture: no git" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fixture_tree "$tmp/wt" HEAD || { echo "fixture: cannot materialise the tree" >&2; exit 2; }
wt="$tmp/wt"
# The clone carries HEAD's script; judge the copy the author is editing instead.
# DOCS_BUILD_SCRIPT overrides the judge target — the revert proof points it at
# the bare form and expects this fixture to fail.
cp "${DOCS_BUILD_SCRIPT:-$repo/scripts/task/docs-build.sh}" "$wt/scripts/task/docs-build.sh"

fails=0
note() { printf '%s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fails=$((fails + 1)); }
ok() { printf 'ok   %s\n' "$*"; }

# One stub nix, behaviour selected by STUB_MODE in the environment.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/nix" <<'STUB'
#!/usr/bin/env bash
case "${STUB_MODE:-success}" in
  capacity)
    echo "error: Cannot build '/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixconfig-docs.drv'." >&2
    echo "       Reason: local builds are disabled (max-jobs = 0)" >&2
    exit 1
    ;;
  sleep)
    sleep 30
    ;;
  nixerror)
    echo "error: attribute 'artifacts' missing" >&2
    exit 1
    ;;
  *)
    printf '/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-nixconfig-docs\n'
    exit 0
    ;;
esac
STUB
chmod +x "$tmp/bin/nix"

# Prepend, never replace: NixOS carries nothing but sh in /usr/bin, so a
# stripped PATH kills coreutils before the script runs. The stub wins the
# `nix` lookup by position; every other tool resolves as normal.
run_case() { # <script> <mode> <timeout> — stdout+stderr captured, rc echoed back via globals
  local script="$1" mode="$2" tmo="$3"
  CASE_OUT="$tmp/case.out"
  PATH="$tmp/bin:$PATH" STUB_MODE="$mode" \
    DOCS_BUILD_BUILDERS="" DOCS_BUILD_TIMEOUT="$tmo" \
    bash "$script" >"$CASE_OUT" 2>&1
  CASE_RC=$?
}

expect() { # <mode> <timeout> <want_rc> <want_pattern> <label>
  local mode="$1" tmo="$2" want_rc="$3" pat="$4" label="$5"
  run_case "$wt/scripts/task/docs-build.sh" "$mode" "$tmo"
  if [ "$CASE_RC" -ne "$want_rc" ]; then
    bad "$label: rc $CASE_RC, wanted $want_rc"
    return
  fi
  if ! grep -qF "$pat" "$CASE_OUT"; then
    bad "$label: rc $CASE_RC but no message matching '$pat'"
    return
  fi
  ok "$label: rc $want_rc, message present"
}

expect capacity 60 2 "this host cannot build" "capacity refusal names exit 2"
expect nixerror 60 4 "nix build failed" "other nix error names exit 4"
expect sleep 2 3 "stopped by the bound" "watchdog/timeout names exit 3"

run_case "$wt/scripts/task/docs-build.sh" success 60
if [ "$CASE_RC" -eq 0 ]; then
  ok "success path exits 0"
else
  bad "success path: rc $CASE_RC, wanted 0"
fi

# Negative control: the bare form this script replaced. The same failure input
# must yield no named code and no named message — if it ever does, this control
# is blind and the gate proves nothing.
cat >"$tmp/bare.sh" <<'BARE'
#!/usr/bin/env bash
nix build --no-link --print-out-paths '.?submodules=1#artifacts.docs' "$@"
BARE
chmod +x "$tmp/bare.sh"
run_case "$tmp/bare.sh" capacity 60
if [ "$CASE_RC" -eq 2 ] && grep -qF "this host cannot build" "$CASE_OUT"; then
  bad "negative control is blind: even the bare form passes the exit-2 assertions"
else
  ok "negative control: bare form gives rc $CASE_RC with no named message — a revert fails this gate"
fi

if [ "$fails" -gt 0 ]; then
  echo "docs-build fixture: $fails case(s) regressed" >&2
  exit 1
fi
echo "docs-build fixture: named exit codes and messages hold, negative control discriminates"
exit 0
