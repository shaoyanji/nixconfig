#!/usr/bin/env bash
# hm-unit-gate.sh — build ONE host's embedded Home Manager generation and prove
# every generated user service/timer can be parsed by systemd-analyze.
#
# The target .wants/ trees are intentionally not walked: they are symlink
# duplicates of the unit files and make systemd-analyze resolve neighbouring
# units by name. Verification uses an empty XDG_CONFIG_HOME for the same reason;
# otherwise a unit already present in the caller's ~/.config/systemd/user can
# contaminate the generated-unit result (measured with the multiline
# vdirsyncer.service regression: live-unit diagnostics appeared while the
# generated unit itself was clean).
#
# Exit: 0 parse-clean, 1 one or more units fail to parse, 2 gate error.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

usage() {
  cat >&2 <<'USAGE'
usage:
  scripts/task/hm-unit-gate.sh [--host HOST] [--user USER] [--timeout SECONDS]
  scripts/task/hm-unit-gate.sh --verify-dir DIR   # fixture harness: DIR contains .service/.timer entries

Builds nixosConfigurations.<host>.config.home-manager.users.<user>.home.activationPackage
with --builders "" and verifies the generation's direct user-unit entries.
USAGE
}

host=${HOST:-}
hm_user=${HM_USER:-devji}
timeout=${EVAL_TIMEOUT:-300}
verify_dir=

while [ $# -gt 0 ]; do
  case "$1" in
    --host) host=${2:-}; shift 2 ;;
    --user) hm_user=${2:-}; shift 2 ;;
    --timeout) timeout=${2:-}; shift 2 ;;
    --verify-dir) verify_dir=${2:-}; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "hm-unit-gate: unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

if ! command -v systemd-analyze >/dev/null 2>&1; then
  echo "hm-unit-gate: systemd-analyze is not on PATH" >&2
  exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/xdg"

bad_re='Unbalanced quoting|fatal error|bad unit file setting|bad-setting|Failed to parse|Invalid section header|Unknown key|Unknown section|Unknown lvalue|Unknown assignment'

print_diag() {
  sed -n '1,20p' "$1" | sed 's/^/  /'
}

verify_units() {
  unit_dir=$1
  label=$2

  if [ ! -d "$unit_dir" ]; then
    echo "hm-unit-gate: user unit directory is absent: $unit_dir" >&2
    return 2
  fi

  count=0
  failures=0
  warnings=0

  while IFS= read -r -d '' unit; do
    count=$((count + 1))
    base=${unit##*/}
    out="$tmp/verify.out"
    : >"$out"

    XDG_CONFIG_HOME="$tmp/xdg" systemd-analyze --user verify "$unit" >"$out" 2>&1
    rc=$?

    if grep -Eqi "$bad_re" "$out"; then
      failures=$((failures + 1))
      echo "FAIL $base: systemd could not parse the generated unit"
      print_diag "$out"
    elif [ "$rc" -ne 0 ]; then
      if [ -s "$out" ]; then
        warnings=$((warnings + 1))
        echo "WARN $base: verify exited $rc with non-fatal diagnostics"
        print_diag "$out"
      else
        failures=$((failures + 1))
        echo "FAIL $base: systemd-analyze exited $rc without a diagnostic"
      fi
    elif [ -s "$out" ]; then
      warnings=$((warnings + 1))
      echo "WARN $base: non-fatal systemd-analyze diagnostics"
      print_diag "$out"
    fi
  done < <(find "$unit_dir" -maxdepth 1 \( -type f -o -type l \) \( -name '*.service' -o -name '*.timer' \) -print0 | sort -z)

  echo "hm-unit-gate[$label]: ${count} unit file(s), ${failures} parse failure(s), ${warnings} non-fatal warning(s)"

  if [ "$count" -eq 0 ]; then
    echo "hm-unit-gate: no generated .service or .timer files found under $unit_dir" >&2
    return 2
  fi
  [ "$failures" -eq 0 ]
}

if [ -n "$verify_dir" ]; then
  verify_units "$verify_dir" fixture
  verify_rc=$?
  case "$verify_rc" in
    0) exit 0 ;;
    1) exit 1 ;;
    *) exit 2 ;;
  esac
fi

if [ -z "$host" ]; then
  echo "hm-unit-gate: pass --host HOST or HOST=name" >&2
  usage
  exit 2
fi
case "$host$hm_user" in
  *[!A-Za-z0-9._-]*)
    echo "hm-unit-gate: host/user contain unsafe characters: host='$host' user='$hm_user'" >&2
    exit 2
    ;;
esac
case "$timeout" in
  ''|*[!0-9]*) echo "hm-unit-gate: --timeout must be integer seconds" >&2; exit 2 ;;
esac

attr=".?submodules=1#nixosConfigurations.\"$host\".config.home-manager.users.\"$hm_user\".home.activationPackage"
build_log="$tmp/build.log"

echo "hm-unit-gate: building $host/$hm_user Home Manager generation (--builders \"\", timeout ${timeout}s)"
if ! bash scripts/task/oom-guard.sh --timeout "$timeout" --label "hm-unit-gate $host" -- \
  nix build --builders "" --no-link --print-out-paths "$attr" >"$build_log" 2>&1; then
  rc=$?
  echo "hm-unit-gate: bounded build failed" >&2
  cat "$build_log" >&2
  exit 2
fi

generation=$(grep '^/nix/store/.*home-manager-generation$' "$build_log" | tail -n 1)
if [ -z "$generation" ] || [ ! -e "$generation" ]; then
  echo "hm-unit-gate: could not identify the built generation in nix output" >&2
  cat "$build_log" >&2
  exit 2
fi

echo "hm-unit-gate: generation $generation"
unit_dir="$generation/home-files/.config/systemd/user"
verify_units "$unit_dir" "$host"
verify_rc=$?
case "$verify_rc" in
  0) exit 0 ;;
  1) exit 1 ;;
  *) exit 2 ;;
esac
