#!/usr/bin/env bash
# Fixture for scripts/task/cv-working-copy-check.sh — the gate on packet inputs.
#
# The real drift is the one the gate was written for, reproduced small: a copy that
# carries prose the corpus no longer has (the 2026-11-28 packet's CV said "thirteen
# NixOS hosts" after the review had replaced it), a copy that differs only in the PII
# block `apps:pii:sync` merges in, which must not be noise, and a host with no copy at
# all, which is CI and must skip rather than fail.
#
# Coverage is asserted both ways, as in tests/apps-scout.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-working-copy-check.sh"
corpus="$here/fixtures/corpus"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

[ -r "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}
for cmd in jq python3; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "fixture: $cmd is missing" >&2
    exit 2
  }
done
[ -r "$corpus/resume.json" ] || {
  echo "fixture: $corpus/resume.json is missing" >&2
  exit 2
}

EXPECTED=(
  "a copy that matches the corpus passes"
  "a copy whose prose the corpus dropped is refused"
  "a copy that differs only in the PII block passes"
  "a host with no working copy skips"
  "a missing corpus is cannot-tell"
  "a copy whose prose the corpus gained is refused"
)

ran=()
failed=0
code=0

# run <case> <config dir> [corpus dir]
run() {
  local case=$1
  shift
  ran+=("$case")
  code=0
  CONFIG="$1" CORPUS="${2:-$corpus}" bash "$gate" >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && printf '  stdout: %s\n' "$(head -c 300 "$work/out")" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 300 "$work/err")" >&2
  failed=1
}

# config <dir> <source copy> — one resume.json, the name the gate looks for.
config() {
  mkdir -p "$1"
  cp "$2" "$1/resume.json"
}

case="a copy that matches the corpus passes"
mkdir -p "$work/agree"
cp "$corpus/resume.json" "$work/agree/resume.json"
run "$case" "$work/agree"
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0"
elif ! grep -qF 'says what' "$work/out"; then
  fail "$case" "stdout: $(head -c 200 "$work/out")"
fi

case="a copy whose prose the corpus dropped is refused"
mkdir -p "$work/stale"
python3 - "$corpus/resume.json" "$work/stale/resume.json" <<'PY'
import json
import sys

source, dest = sys.argv[1], sys.argv[2]
with open(source, encoding="utf-8") as fh:
    resume = json.load(fh)
resume["basics"]["summary"] = resume["basics"]["summary"].replace("25 NixOS hosts", "thirteen NixOS hosts")
with open(dest, "w", encoding="utf-8") as fh:
    json.dump(resume, fh, ensure_ascii=False, indent=2)
PY
run "$case" "$work/stale"
if [ "$code" != 1 ]; then
  fail "$case" "exit $code, expected 1"
elif ! grep -qF 'thirteen NixOS hosts' "$work/err"; then
  fail "$case" "the stale line is not named"
fi

case="a copy that differs only in the PII block passes"
mkdir -p "$work/pii"
python3 - "$corpus/resume.json" "$work/pii/resume.json" <<'PY'
import json
import sys

source, dest = sys.argv[1], sys.argv[2]
with open(source, encoding="utf-8") as fh:
    resume = json.load(fh)
resume["basics"].update(
    {
        "email": "someone@example.invalid",
        "phone": "+49 000 000000",
        "image": "https://example.invalid/portrait.png",
        "signature": "https://example.invalid/signature.png",
        "url": "https://example.invalid",
        "location": {"address": "Beispielweg 1", "city": "Beispielstadt", "postalCode": "00000"},
        "profiles": [{"network": "GitHub", "username": "someone"}],
    }
)
with open(dest, "w", encoding="utf-8") as fh:
    json.dump(resume, fh, ensure_ascii=False, indent=2)
PY
run "$case" "$work/pii"
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0 (the PII block is not drift)"
fi

case="a host with no working copy skips"
mkdir -p "$work/empty"
run "$case" "$work/empty"
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0"
elif ! grep -qF 'skip' "$work/out"; then
  fail "$case" "nothing says the copy was skipped"
fi

case="a missing corpus is cannot-tell"
run "$case" "$work/agree" "$work/no-corpus"
if [ "$code" != 2 ]; then
  fail "$case" "exit $code, expected 2"
elif ! grep -qF 'no corpus' "$work/err"; then
  fail "$case" "stderr: $(head -c 200 "$work/err")"
fi

case="a copy whose prose the corpus gained is refused"
mkdir -p "$work/ahead"
python3 - "$corpus/resume.json" "$work/ahead/resume.json" <<'PY'
import json
import sys

source, dest = sys.argv[1], sys.argv[2]
with open(source, encoding="utf-8") as fh:
    resume = json.load(fh)
resume["basics"]["summary"] += " US citizen with German permanent residence; no sponsorship required."
with open(dest, "w", encoding="utf-8") as fh:
    json.dump(resume, fh, ensure_ascii=False, indent=2)
PY
run "$case" "$work/ahead"
if [ "$code" != 1 ]; then
  fail "$case" "exit $code, expected 1"
elif ! grep -qF 'no sponsorship required' "$work/err"; then
  fail "$case" "the added line is not named"
fi

for case in "${EXPECTED[@]}"; do
  seen=0
  for ran_case in "${ran[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$case" "listed in EXPECTED but never ran"
done
for ran_case in "${ran[@]}"; do
  seen=0
  for case in "${EXPECTED[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$ran_case" "ran but is not in EXPECTED"
done

if [ "$failed" != 0 ]; then
  echo "cv-working-copy: fixture failed" >&2
  exit 1
fi
printf 'ok   cv-working-copy: %d cases\n' "${#EXPECTED[@]}"
