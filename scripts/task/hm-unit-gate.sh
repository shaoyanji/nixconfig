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
# `--live DIR` is the deliberate exception: it reads the installed user units.
# Each one is copied with its activated dependency closure before verification
# so one unrelated bad sibling cannot make every live unit look unparsable; the
# bytes under test are still exactly the installed unit bytes.
#
# The activation package is resolved from the host's `inventory.toml` kind, not
# assumed: an embedded nixos/darwin host carries Home Manager as a module, while a
# standalone home host (lumi) IS the home configuration. Hardcoding the embedded
# path made `HOST=lumi` fail with "flake does not provide attribute".
#
# Exit: 0 parse-clean, 1 one or more units fail to parse, 2 gate error —
# including the buildless-host wall, which prints a cannot-tell line naming
# the unwitnessed parse proof so the task wrapper can tell it from a real
# gate error.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

usage() {
  cat >&2 <<'USAGE'
usage:
  scripts/task/hm-unit-gate.sh [--host HOST] [--user USER] [--timeout SECONDS] [--inventory PATH]
  scripts/task/hm-unit-gate.sh --verify-dir DIR   # fixture harness: DIR contains .service/.timer entries
  scripts/task/hm-unit-gate.sh --live [DIR]       # verify installed user units (default XDG)
  scripts/task/hm-unit-gate.sh --live-if-host HOST # live probe, only when HOST is this machine
  scripts/task/hm-unit-gate.sh --print-attr HOST  # print HOST's activation attribute and exit

Builds the host's Home Manager generation with --builders "" and verifies the
generation's direct user-unit entries. The attribute follows the host's kind in
inventory.toml: an embedded host is
<kind>Configurations.<host>.config.home-manager.users.<user>.home.activationPackage,
and a standalone home host (`kind = "home"`) is homeConfigurations.<host>.
USAGE
}

host=${HOST:-}
hm_user=${HM_USER:-devji}
timeout=${EVAL_TIMEOUT:-300}
verify_dir=
live_dir=
live_if_host=
inventory=${HM_UNIT_INVENTORY:-$ROOT/inventory.toml}
print_attr=

while [ $# -gt 0 ]; do
  case "$1" in
    --host) host=${2:-}; shift 2 ;;
    --user) hm_user=${2:-}; shift 2 ;;
    --timeout) timeout=${2:-}; shift 2 ;;
    --verify-dir) verify_dir=${2:-}; shift 2 ;;
    --live)
      if [ $# -gt 1 ] && [ -n "$2" ] && [ "${2#--}" = "$2" ]; then
        live_dir=$2
        shift 2
      else
        live_dir=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
        shift
      fi
      ;;
    --live-if-host) live_if_host=${2:-}; shift 2 ;;
    --inventory) inventory=${2:-}; shift 2 ;;
    --print-attr) print_attr=${2:-}; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "hm-unit-gate: unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

host_kind() { # HOST -> kind on stdout; 2 = not in the inventory, or unreadable
  python3 - "$inventory" "$1" <<'PY'
import sys
import tomllib

inventory, host = sys.argv[1], sys.argv[2]
try:
    with open(inventory, "rb") as f:
        hosts = tomllib.load(f).get("hosts", {})
except (OSError, tomllib.TOMLDecodeError) as exc:
    print(f"hm-unit-gate: cannot read {inventory}: {exc}", file=sys.stderr)
    sys.exit(2)
kind = (hosts.get(host) or {}).get("kind")
if not kind:
    print(f"hm-unit-gate: host {host} is not in {inventory}", file=sys.stderr)
    sys.exit(2)
print(kind)
PY
}

host_fqdn() { # HOST -> the inventory hostname, falling back to the host key
  python3 - "$inventory" "$1" <<'PY'
import sys
import tomllib

inventory, host = sys.argv[1], sys.argv[2]
try:
    with open(inventory, "rb") as f:
        hosts = tomllib.load(f).get("hosts", {})
except (OSError, tomllib.TOMLDecodeError) as exc:
    print(f"hm-unit-gate: cannot read {inventory}: {exc}", file=sys.stderr)
    sys.exit(2)
record = hosts.get(host)
if record is None:
    print(f"hm-unit-gate: host {host} is not in {inventory}", file=sys.stderr)
    sys.exit(2)
print(record.get("hostname") or host)
PY
}

activation_attr() { # KIND HOST USER -> flake attribute
  case "$1" in
    nixos) printf '.?submodules=1#nixosConfigurations."%s".config.home-manager.users."%s".home.activationPackage' "$2" "$3" ;;
    darwin) printf '.?submodules=1#darwinConfigurations."%s".config.home-manager.users."%s".home.activationPackage' "$2" "$3" ;;
    home) printf '.?submodules=1#homeConfigurations."%s".activationPackage' "$2" ;;
    *) return 1 ;;
  esac
}

if ! command -v systemd-analyze >/dev/null 2>&1; then
  echo "hm-unit-gate: systemd-analyze is not on PATH" >&2
  exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/xdg" "$tmp/runtime"
chmod 700 "$tmp/runtime"

bad_re='Unbalanced quoting|fatal error|bad unit file setting|bad-setting|Failed to parse|Invalid section header|Unknown key|Unknown section|Unknown lvalue|Unknown assignment|Failed to initialize manager|Failed to lookup RuntimeDirectory path'

print_diag() {
  sed -n '1,20p' "$1" | sed 's/^/  /'
}

copy_unit_closure() { # SOURCE_DIR TARGET_DIR UNIT — copy UNIT plus activated units it names
  local source_dir=$1 target_dir=$2 initial=$3
  local copied current dep
  local -a pending=("$initial")
  copied=" "

  while [ "${#pending[@]}" -gt 0 ]; do
    current=${pending[0]}
    pending=("${pending[@]:1}")
    case "$copied" in
      *" $current "*) continue ;;
    esac
    if [ ! -e "$source_dir/$current" ] && [ ! -L "$source_dir/$current" ]; then
      continue
    fi
    if ! cp -L "$source_dir/$current" "$target_dir/$current"; then
      return 1
    fi
    copied+="$current "

    while IFS= read -r dep; do
      [ "$dep" = "$current" ] && continue
      case "$copied" in
        *" $dep "*) continue ;;
      esac
      if [ -e "$source_dir/$dep" ] || [ -L "$source_dir/$dep" ]; then
        pending+=("$dep")
      fi
    done < <(grep -Eo '[[:alnum:]_.@-]+\.(service|timer|socket|target|path|mount|automount|swap|device|scope|slice)' "$target_dir/$current" 2>/dev/null | sort -u)
  done
}

verify_units() {
  unit_dir=$1
  label=$2
  xdg_home=$3
  copy_units=${4:-}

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

    verify_path=$unit
    if [ "$copy_units" = copy ]; then
      isolated="$tmp/isolated-$count"
      mkdir -p "$isolated"
      if ! copy_unit_closure "$unit_dir" "$isolated" "$base"; then
        failures=$((failures + 1))
        echo "FAIL $base: could not copy the installed unit for verification"
        continue
      fi
      verify_path="$isolated/$base"
    fi

    XDG_CONFIG_HOME="$xdg_home" XDG_RUNTIME_DIR="$tmp/runtime" systemd-analyze --user verify "$verify_path" >"$out" 2>&1
    rc=$?

    if grep -Eqi "$bad_re" "$out"; then
      failures=$((failures + 1))
      echo "FAIL $base: systemd could not parse the unit"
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
  verify_units "$verify_dir" generated-fixture "$tmp/xdg"
  verify_rc=$?
  case "$verify_rc" in 0) exit 0 ;; 1) exit 1 ;; *) exit 2 ;; esac
fi

if [ -n "$live_dir" ]; then
  live_dir=${live_dir%/}
  verify_units "$live_dir" live "$tmp/xdg" copy
  verify_rc=$?
  case "$verify_rc" in 0) exit 0 ;; 1) exit 1 ;; *) exit 2 ;; esac
fi

# --live-if-host is `checks:host`'s form: activated user units exist only on the
# machine that owns them, so a remote HOST skips instead of reading the caller's
# own directory and calling it that host's state. The identity is the inventory
# `hostname` (vera -> vera-elven-goddess), not the key, and HM_UNIT_LOCAL_HOST
# replaces `uname -n` so `checks:units:home:test` can prove both branches.
if [ -n "$live_if_host" ]; then
  command -v python3 >/dev/null 2>&1 || {
    echo "hm-unit-gate: python3 is required to read the host identity from $inventory" >&2
    exit 2
  }
  want=$(host_fqdn "$live_if_host") || exit "$?"
  want=${want%%.*}
  here=${HM_UNIT_LOCAL_HOST:-$(uname -n)}
  here=${here%%.*}
  if [ "$want" != "$here" ]; then
    echo "hm-unit-gate[live]: SKIP $live_if_host ($want) — this machine is $here; see checks:host"
    exit 0
  fi
  live_dir=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
  live_dir=${live_dir%/}
  if [ ! -d "$live_dir" ]; then
    echo "hm-unit-gate[live]: SKIP — no activated unit directory at $live_dir"
    exit 0
  fi
  if ! find "$live_dir" -maxdepth 1 \( -type f -o -type l \) \( -name '*.service' -o -name '*.timer' \) -print -quit | grep -q .; then
    echo "hm-unit-gate[live]: SKIP — $live_dir holds no .service/.timer"
    exit 0
  fi
  verify_units "$live_dir" live "$tmp/xdg" copy
  verify_rc=$?
  case "$verify_rc" in 0) exit 0 ;; 1) exit 1 ;; *) exit 2 ;; esac
fi

if [ -z "$host" ] && [ -n "$print_attr" ]; then
  host=$print_attr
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

command -v python3 >/dev/null 2>&1 || {
  echo "hm-unit-gate: python3 is required to read the host kind from $inventory" >&2
  exit 2
}

kind=$(host_kind "$host")
kind_rc=$?
[ "$kind_rc" -eq 0 ] || exit "$kind_rc"

attr=$(activation_attr "$kind" "$host" "$hm_user")
if [ $? -ne 0 ]; then
  echo "hm-unit-gate: kind '$kind' ($host) has no Home Manager generation this gate builds" >&2
  exit 2
fi

if [ -n "$print_attr" ]; then
  printf '%s\n' "$attr"
  exit 0
fi

build_log="$tmp/build.log"

echo "hm-unit-gate: building $host/$hm_user Home Manager generation (kind=$kind, --builders \"\", timeout ${timeout}s)"
if ! bash scripts/task/oom-guard.sh --timeout "$timeout" --label "hm-unit-gate $host" -- \
  nix build --builders "" --no-link --print-out-paths "$attr" >"$build_log" 2>&1; then
  rc=$?
  # The buildless-host wall is not a red unit: eval is already proven (the
  # derivations were constructed), only the parse witness is unwitnessed. On a
  # host pinned max-jobs = 0 with no builders every realise is impossible by
  # deliberate invariant, so report cannot-tell instead of a gate error — the
  # live mode still proves the installed units parse.
  if [ "$(nix config show max-jobs 2>/dev/null)" = "0" ] && [ -z "$(nix config show builders 2>/dev/null)" ] \
    && grep -q 'local builds are disabled' "$build_log"; then
    echo "hm-unit-gate: cannot-tell — host cannot build locally (max-jobs = 0, no builders); the eval leg is proven, the parse witness needs a realise" >&2
    exit 2
  fi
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
verify_units "$unit_dir" "$host" "$tmp/xdg"
verify_rc=$?
case "$verify_rc" in
  0) exit 0 ;;
  1) exit 1 ;;
  *) exit 2 ;;
esac
