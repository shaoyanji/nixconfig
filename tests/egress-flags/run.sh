#!/usr/bin/env bash
# Regression fixture for `task checks:egress:flags` — the static flag gate must
# refuse drift in both directions, and must not be fooled by a flag set that
# agrees on paper while a lane flag has regained a default.
#
# Each case seeds a copy of the two sources under a temp ROOT, breaks one rule,
# and requires exit 1 with that rule named. The live tree must exit 0 first, so a
# gate that has stopped reading either file cannot pass by failing closed.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/egress-flags-check.sh"
src_go="$repo/modules/services/fetch-broker/main.go"
src_nix="$repo/modules/services/fetch-broker.nix"

for f in "$gate" "$src_go" "$src_nix"; do
  [ -f "$f" ] || { echo "fixture: no $f" >&2; exit 2; }
done

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

seed() {
  local dir="$tmp/$1"
  mkdir -p "$dir/modules/services/fetch-broker"
  cp "$src_go" "$dir/modules/services/fetch-broker/main.go"
  cp "$src_nix" "$dir/modules/services/fetch-broker.nix"
  printf '%s\n' "$dir"
}

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

expect_ok() {
  local dir
  dir="$(seed live)"
  local out rc
  out="$(ROOT="$dir" bash "$gate" 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "ok   the live flag sets agree"
  else
    report "live tree: rc=$rc — expected exit 0" "$out"
  fi
}

# arg verifies one seeded break: exit 1 and the rule's marker in the output.
arg() {
  local dir="$1" marker="$2" label="$3" out rc
  out="$(ROOT="$dir" bash "$gate" 2>&1)"
  rc=$?
  case "$out" in
    *"$marker"*) ;;
    *) report "$label: the gate did not name $marker (rc=$rc)" "$out"; return ;;
  esac
  if [ "$rc" -eq 1 ]; then
    echo "ok   $label"
  else
    report "$label: rc=$rc — expected exit 1" "$out"
  fi
}

expect_ok

# 1. A registered flag the module stops passing: it silently takes its default.
d="$(seed unpassed)"
python3 - "$d/modules/services/fetch-broker.nix" <<'PY'
import re, sys
p = sys.argv[1]
t = open(p).read()
t = re.sub(r'\n\s*"-render-door"\n\s*cfg\.renderDoor', "", t)
open(p, "w").write(t)
PY
grep -q '"-render-door"' "$d/modules/services/fetch-broker.nix" &&
  { echo "fixture: the render-door pair was not removed" >&2; exit 2; }
arg "$d" 'flag-unpassed' "a flag the module no longer passes is refused"

# 2. A flag the module passes that the binary never registers: argv vs definition.
d="$(seed undefined)"
python3 - "$d/modules/services/fetch-broker.nix" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
t = t.replace('    (toString cfg.maxBodyBytes)\n  ];',
              '    (toString cfg.maxBodyBytes)\n    "-exit-iface"\n    cfg.exitIface\n  ];')
open(p, "w").write(t)
PY
grep -q '"-exit-iface"' "$d/modules/services/fetch-broker.nix" ||
  { echo "fixture: the extra flag was not inserted" >&2; exit 2; }
arg "$d" 'flag-undefined' "a flag the binary never defines is refused"

# 3. A lane proxy that regains a default: no build can be made to refuse.
d="$(seed default)"
python3 - "$d/modules/services/fetch-broker/main.go" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
t = t.replace('flag.String("us-proxy", "",',
              'flag.String("us-proxy", "http://lumi.cloudforest-kardashev.ts.net:8470",')
open(p, "w").write(t)
PY
grep -q 'flag.String("us-proxy", "http' "$d/modules/services/fetch-broker/main.go" ||
  { echo "fixture: the baked-in default was not applied" >&2; exit 2; }
arg "$d" 'lane-default' "a baked-in lane address is refused"

# 4. The refusal deleted while the default stays empty: the broker starts with no
# lane proxy and leaves by this host.
d="$(seed refusal)"
python3 - "$d/modules/services/fetch-broker/main.go" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
needle = '\tif usProxy == "" || localProxy == "" {'
start = t.index(needle)
end = t.index("\t}\n", t.index("return nil, errors.New(", start)) + 3
open(p, "w").write(t[:start] + t[end:])
PY
grep -q 'both -us-proxy and -local-proxy are required' "$d/modules/services/fetch-broker/main.go" &&
  { echo "fixture: the refusal was not removed" >&2; exit 2; }
arg "$d" 'no-refusal' "an empty lane flag with no refusal is refused"

# 5. No source at all is cannot-tell, never a pass.
d="$tmp/empty"
mkdir -p "$d"
out="$(ROOT="$d" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'cannot tell'; then
  echo "ok   a missing source exits 2, not 0"
else
  report "missing source: rc=$rc — expected exit 2 with 'cannot tell'" "$out"
fi

exit "$fail"
