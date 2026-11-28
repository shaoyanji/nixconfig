#!/usr/bin/env bash
# Regression fixture for `task checks:wrangler` — the lookup gate must refuse a
# publish path that stops asking the question.
#
# The gate had no fixture and, worse, no hermetic input: with no wrangler in the
# store it skipped the legs it exists for and still passed. `SCRIPT=` now lets a
# case point the gate at a broken copy, and the gate seeds its own binary, so the
# order WRANGLER, PATH, store, nix is asked on any host.
#
# Cases: the live script passes; three seeded regressions each exit 1 —
#   a: the WRANGLER branch removed, so a wrong override is replaced by the PATH
#      copy instead of refused;
#   b: the `--which` early exit removed, so finding a binary starts needing sops;
#   c: the token read skipped, so a real run proceeds with sops refusing.
# Vars: GATE= (the gate under test; `git show <rev>:<path>` reproduces the red)
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate=${GATE:-$repo/scripts/task/wrangler-lookup-check.sh}
script="$repo/scripts/task/wrangler.sh"

for f in "$gate" "$script"; do
  [ -f "$f" ] || { echo "fixture: no $f" >&2; exit 2; }
done

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A copy needs its sibling library, or it dies in `paths.sh` before any rule is
# asked — and a fixture that cannot run its input proves nothing about the gate.
mkdir -p "$tmp/dup/scripts/task/lib"
cp "$repo/scripts/task/lib/paths.sh" "$tmp/dup/scripts/task/lib/"
copy() { cp "$script" "$tmp/dup/scripts/task/$1"; printf '%s\n' "$tmp/dup/scripts/task/$1"; }

report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -8
  fail=1
}

# Case 1 — the live script.
out="$(bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok   the live publish path passes every hermetic leg"
else
  report "live script: rc=$rc — expected exit 0" "$out"
fi

# Case 2 — the override branch deleted: a wrong WRANGLER is then silently
# replaced by whatever PATH offers.
broken="$(copy no-override.sh)"
python3 - "$broken" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path).read()
start = text.index('  if [ -n "${WRANGLER:-}" ]; then')
end = text.index('  local found', start)
open(path, "w").write(text[:start] + text[end:])
PY
if grep -q 'WRANGLER:-' "$broken"; then
  echo "fixture: the WRANGLER branch was not removed" >&2
  exit 2
fi
out="$(SCRIPT="$broken" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'accepted or replaced'; then
  echo "ok   an override branch that is gone is refused, exit 1"
else
  report "no override: rc=$rc — expected exit 1 naming the honoured leg" "$out"
fi

# Case 3 — the `--which` early exit removed: finding a binary starts needing the
# secret, so an age-keyless host cannot look one up at all.
broken="$(copy no-which.sh)"
python3 - "$broken" <<'PY'
import sys
path = sys.argv[1]
text = open(path).read()
start = text.index('if [ "${1:-}" = "--which" ]; then')
end = text.index('secrets=$(apikeys_file)', start)
open(path, "w").write(text[:start] + text[end:])
PY
if grep -q -- '--which" \]' "$broken"; then
  echo "fixture: the --which exit was not removed" >&2
  exit 2
fi
out="$(SCRIPT="$broken" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q -- '^FAIL --which'; then
  echo "ok   a lookup that reads the secret is refused, exit 1"
else
  report "secret-reading lookup: rc=$rc — expected exit 1 naming the sops leg" "$out"
fi

# Case 4 — the token read skipped: a real run would proceed with sops refusing.
broken="$(copy no-token.sh)"
sed -i 's|^token="$(sops -d --extract .*|token="stub-token"|' "$broken"
if ! grep -q 'stub-token' "$broken"; then
  echo "fixture: the token read was not replaced" >&2
  exit 2
fi
# The copy lives outside the repo, so the secrets plane is named explicitly: the
# case is about a run that ignores a refusing sops, not about a missing file.
printf 'CLOUDFLARE:\n  API:\n    TOKEN: x\n' >"$tmp/fake-apikeys.yaml"
out="$(NIXCONFIG_APIKEYS="$tmp/fake-apikeys.yaml" SCRIPT="$broken" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'proceeded with sops refusing'; then
  echo "ok   a run that ignores a refusing sops is refused, exit 1"
else
  report "ignored sops: rc=$rc — expected exit 1 naming the token leg" "$out"
fi

exit "$fail"
