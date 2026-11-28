#!/usr/bin/env bash
# Fixture for scripts/task/letter-record-check.sh — the gate on cover letters.
#
# The record cases are the hazard the template's defaults create: a letter.json
# without a closing still compiles, printing "Mit freundlichen Grüßen" that the
# operator never wrote, and one without paragraphs compiles to a letter with no
# body while the build's page budget stays green. The packet cases need a built
# packet, so they run only when one is present (PACKET_DIR=, else the example
# packet a previous `task agents:apps:packet EXAMPLE=1` left behind) and are
# skipped out loud otherwise — a sandbox with no read-back says so rather than
# claiming the parity was proved.
#
# Coverage is asserted both ways among the cases that ran, as in tests/apps-scout.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/letter-record-check.sh"
example="$repo/modules/plugins/appflow/templates/example/letter.json"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

[ -r "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}
command -v python3 >/dev/null 2>&1 || {
  echo "fixture: python3 is missing" >&2
  exit 2
}
[ -r "$example" ] || {
  echo "fixture: $example is missing" >&2
  exit 2
}

# A packet is optional. Without one the record legs still prove the gate; with one
# the read-back is proved too.
packet="${PACKET_DIR:-}"
if [ -z "$packet" ]; then
  for candidate in /tmp/appflow-packet-example /tmp/lg; do
    [ -f "$candidate/anschreiben.pdf" ] && packet=$candidate && break
  done
fi
if [ -n "$packet" ] && [ ! -f "$packet/anschreiben.pdf" ]; then
  echo "fixture: PACKET_DIR=$packet has no anschreiben.pdf" >&2
  exit 2
fi

EXPECTED=(
  "the example record passes"
  "a record without a closing is refused"
  "a record without paragraphs is refused"
  "a blank paragraph is refused"
  "a missing record is cannot-tell"
)
if [ -n "$packet" ]; then
  EXPECTED+=(
    "a built packet matches its record"
    "a record the PDF does not carry is refused"
    "a packet without a letter PDF is cannot-tell"
  )
fi

ran=()
failed=0
code=0

# run <case> <env assignments...> -- <args...> is overkill here: the gate reads
# two variables, so a case sets them and calls check.
check() {
  local case=$1
  shift
  ran+=("$case")
  code=0
  # The gate is named on every call: `env` with assignments and no command just
  # prints the environment, and a fixture that did that once put the session's
  # keys into its own failure output.
  env "$@" bash "$gate" >"$work/out" 2>"$work/err" || code=$?
}

gate_env=("RECORDS=$example") # the default, stated so a case can override it

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && printf '  stdout: %s\n' "$(head -c 300 "$work/out")" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 300 "$work/err")" >&2
  failed=1
}

expect() {
  local case=$1 want=$2 needle=$3
  shift 3
  check "$case" "$@"
  if [ "$code" != "$want" ]; then
    fail "$case" "exit $code, expected $want"
  elif [ -n "$needle" ] && ! grep -qF -- "$needle" "$work/err" "$work/out"; then
    fail "$case" "nothing names \"$needle\""
  fi
}

# A record that used to be complete, with one field taken away.
drop() {
  local out=$1 key=$2
  python3 - "$example" "$out" "$key" <<'PY'
import json
import sys

source, dest, key = sys.argv[1], sys.argv[2], sys.argv[3]
with open(source, encoding="utf-8") as fh:
    letter = json.load(fh)
if key == "blank":
    letter["paragraphs"][0] = "   "
else:
    letter.pop(key, None)
with open(dest, "w", encoding="utf-8") as fh:
    json.dump(letter, fh, ensure_ascii=False, indent=2)
PY
}

case="the example record passes"
check "$case" "${gate_env[@]}"
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0"
elif ! grep -qF 'carry subject, salutation, paragraphs and closing' "$work/out"; then
  fail "$case" "stdout: $(head -c 200 "$work/out")"
elif [ -n "$packet" ] && ! grep -qF 'skip packet' "$work/out"; then
  fail "$case" "no PACKET given and no skip line"
fi

drop "$work/no-closing.json" closing
expect "a record without a closing is refused" 1 "would print its own default" \
  "RECORDS=$work/no-closing.json"
drop "$work/no-paragraphs.json" paragraphs
expect "a record without paragraphs is refused" 1 "no paragraphs" \
  "RECORDS=$work/no-paragraphs.json"
drop "$work/blank.json" blank
expect "a blank paragraph is refused" 1 "paragraph 1 is blank" "RECORDS=$work/blank.json"
expect "a missing record is cannot-tell" 2 "cannot read $work/no-such.json" \
  "RECORDS=$work/no-such.json"

if [ -n "$packet" ]; then
  expect "a built packet matches its record" 0 "matches" \
    "${gate_env[@]}" "PACKET=$packet"
  python3 - "$example" "$work/rewritten.json" <<'PY'
import json
import sys

source, dest = sys.argv[1], sys.argv[2]
with open(source, encoding="utf-8") as fh:
    letter = json.load(fh)
letter["paragraphs"][0] = "Ein Absatz, den dieses Anschreiben nie erreicht hat."
with open(dest, "w", encoding="utf-8") as fh:
    json.dump(letter, fh, ensure_ascii=False, indent=2)
PY
  expect "a record the PDF does not carry is refused" 1 "is in the record and not in the PDF" \
    "RECORDS=$work/rewritten.json" "PACKET=$packet"
  mkdir -p "$work/hollow"
  expect "a packet without a letter PDF is cannot-tell" 2 "no anschreiben.pdf" \
    "${gate_env[@]}" "PACKET=$work/hollow"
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
  echo "cv-letter: fixture failed" >&2
  exit 1
fi
if [ -z "$packet" ]; then
  printf 'ok   cv-letter: %d cases (packet legs skipped: no built packet)\n' "${#EXPECTED[@]}"
else
  printf 'ok   cv-letter: %d cases, packet legs on %s\n' "${#EXPECTED[@]}" "$packet"
fi
