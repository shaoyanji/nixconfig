#!/usr/bin/env bash
# Regression fixture for the aphotos_fail reporter in
# modules/services/immich-amazon-import.nix — the function that speaks now that
# --quiet removed the 100k-lines-a-day progress stream.
#
# What it pins, because the trap is structural: the sync script runs under
# `set -euo pipefail`, and the reporter's first line was
#   detail=$(jq … "$json" 2>/dev/null | head -c 300)
# A missing or malformed JSON envelope fails jq, pipefail fails the pipeline,
# the assignment carries the status, and set -e exits the shell INSIDE the one
# function that exists to speak — a loud failure turned silent exactly when it
# mattered. awk on a missing stderr capture is the same trap, and an empty
# line count would then crash the `-gt` comparison itself.
#
# The function under test is extracted from the module file itself — line
# range, not a transcription — so the fixture tests the shipped text.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
module="$repo/modules/services/immich-amazon-import.nix"
[ -f "$module" ] || { echo "fixture: $module missing" >&2; exit 2; }
command -v jq >/dev/null || { echo "fixture: jq is not on PATH" >&2; exit 2; }

fail=0
cases=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
check() {
  cases=$((cases + 1))
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$3' want '$2'"; fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Extract the shipped function: from its definition line to the closing brace
# at the same indentation, first match only.
awk '/aphotos_fail\(\) {/ {infn=1} infn {print} infn && /^    \}$/ {exit}' \
  "$module" >"$work/aphotos_fail.sh"
grep -q 'aphotos_fail()' "$work/aphotos_fail.sh" || {
  echo "fixture: aphotos_fail no longer extracts from $module — the shape changed" >&2
  exit 2
}

# Run one case in a fresh shell with the sync script's exact shell options.
run_case() { # json-content-mode err-content-mode args...
  local json_mode="$1" err_mode="$2" rc_arg="$3" what="$4"
  (
    set -euo pipefail
    cd "$work"
    aphotos_err="$work/aphotos.err"
    case $err_mode in
      present) printf 'chunk fail one\nchunk fail two\n' >"$aphotos_err" ;;
      absent) rm -f "$aphotos_err" ;;
    esac
    case $json_mode in
      valid-error) printf '{"error":{"code":"AUTH","message":"expired"}}' >"$work/page.json" ;;
      valid-clean) printf '{"data":{"items":[]}}' >"$work/page.json" ;;
      malformed) printf '{not json' >"$work/page.json" ;;
      missing) rm -f "$work/page.json" ;;
    esac
    . "$work/aphotos_fail.sh"
    aphotos_fail "$rc_arg" "$what" "$work/page.json"
    echo "REPORTER-COMPLETED"
  ) 2>&1
}

# --- the reporter completes when the envelope is missing entirely ------------
out=$(run_case missing absent 5 "search 2004@0"); rc=$?
check "a missing envelope cannot kill the reporter (exit)" 0 "$rc"
cases=$((cases + 1))
case $out in *REPORTER-COMPLETED*) ok "a missing envelope cannot kill the reporter" ;; *) bad "reporter died silent: $out" ;; esac
cases=$((cases + 1))
case $out in *"search 2004@0 failed (exit 5)"*) ok "the failure line still names the call and the exit" ;; *) bad "failure line missing: $out" ;; esac

# --- a malformed envelope cannot kill the reporter either ---------------------
out=$(run_case malformed absent 5 "search 2004@0"); rc=$?
check "a malformed envelope cannot kill the reporter (exit)" 0 "$rc"
cases=$((cases + 1))
case $out in *REPORTER-COMPLETED*) ok "a malformed envelope cannot kill the reporter" ;; *) bad "reporter died silent: $out" ;; esac

# --- the stderr capture missing: awk must not kill it either ------------------
out=$(run_case valid-clean absent 5 "search 2004@0"); rc=$?
check "a missing stderr capture cannot kill the reporter" 0 "$rc"
cases=$((cases + 1))
case $out in *REPORTER-COMPLETED*) ok "a missing stderr capture cannot kill the reporter" ;; *) bad "reporter died silent: $out" ;; esac

# --- the healthy paths still report fully -------------------------------------
out=$(run_case valid-error present 2 "search 2004@0")
cases=$((cases + 1))
case $out in *"authentication expired"*) ok "exit 2 names the auth action" ;; *) bad "auth action missing: $out" ;; esac
cases=$((cases + 1))
case $out in *"aphotos error:"*AUTH*) ok "a valid envelope's error detail prints" ;; *) bad "error detail missing: $out" ;; esac
cases=$((cases + 1))
case $out in *"chunk fail two"*) ok "the bounded stderr tail prints when present" ;; *) bad "stderr tail missing: $out" ;; esac

out=$(run_case valid-clean present 8 "download batch 2004-03")
cases=$((cases + 1))
case $out in *"CONFIG_ERROR"*) ok "exit 8 names the config action" ;; *) bad "config action missing: $out" ;; esac
cases=$((cases + 1))
case $out in *"aphotos error:"*) bad "a clean envelope must not invent an error detail: $out" ;; *) ok "a clean envelope prints no invented detail" ;; esac

echo "immich-amazon-import fixture: $cases cases"
[ "$fail" = 0 ] && echo "immich-amazon-import:test: all cases pass"
exit "$fail"
