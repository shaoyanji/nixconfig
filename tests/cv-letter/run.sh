#!/usr/bin/env bash
# Fixture for scripts/task/letter-record-check.sh — the gate on cover letters.
#
# The record cases are the hazard the template's defaults create: a letter.json
# without a closing still compiles, printing "Mit freundlichen Grüßen" that the
# operator never wrote, and one without paragraphs compiles to a letter with no
# body while the build's page budget stays green.
#
# The packet legs read a finished PDF back, and the gate shells out to `pdftotext`
# and `pdfinfo` to do it — so the fixture stubs both and runs them on an artifact
# it owns. That is what makes the read-back covered everywhere, not only where
# somebody left a real packet behind: an extracted text that carries the record
# passes, one that lost a paragraph fails, an untagged PDF fails, and a packet with
# no letter is cannot-tell. When a real packet is present (PACKET_DIR=, else the
# example packet a previous `task agents:apps:packet EXAMPLE=1` left behind) the
# parity is also proved against poppler itself, and those legs are skipped out loud
# otherwise rather than reported as proved.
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
if [ "$packet" = none ]; then
  # PACKET_DIR=none: the offline shape, with the stub read-back and no real packet
  # even when this host happens to have one in /tmp.
  packet=""
elif [ -z "$packet" ]; then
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
  "a stub-read packet matches its record"
  "a paragraph the PDF lost is refused"
  "an untagged letter PDF is refused"
  "a packet without a letter PDF is cannot-tell"
)
if [ -n "$packet" ]; then
  EXPECTED+=(
    "a built packet matches its record"
    "a record the PDF does not carry is refused"
  )
fi

# The read-back's two external tools, stubbed: `pdftotext` answers with a text file
# the case names, `pdfinfo` reports the tag the case names. The PDF itself is a
# placeholder — nothing in the gate opens it except through these two.
stub="$work/bin"
pkt="$work/packet"
mkdir -p "$stub" "$pkt" "$work/hollow"
printf '%%PDF-1.7 fixture\n' >"$pkt/anschreiben.pdf"
cat >"$stub/pdfinfo" <<'EOF'
#!/usr/bin/env bash
printf 'Title: fixture\nTagged:         %s\n' "${PDF_TAGGED:-yes}"
EOF
cat >"$stub/pdftotext" <<'EOF'
#!/usr/bin/env bash
cat "${PDF_TEXT:?PDF_TEXT is not set}"
EOF
chmod +x "$stub/pdfinfo" "$stub/pdftotext"

python3 - "$example" "$work/text-good" "$work/text-lost" <<'PY'
import json
import sys

source, good, lost = sys.argv[1], sys.argv[2], sys.argv[3]
with open(source, encoding="utf-8") as fh:
    letter = json.load(fh)
parts = [letter["subject"], letter["salutation"], *letter["paragraphs"], letter["closing"]]
with open(good, "w", encoding="utf-8") as fh:
    fh.write("\n\n".join(parts) + "\n")
# The same letter with its first paragraph never reaching the page — a template
# that drops a block, which compiles cleanly and passes a page count.
with open(lost, "w", encoding="utf-8") as fh:
    fh.write("\n\n".join([parts[0], parts[1], *parts[3:]]) + "\n")
PY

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

# The packet legs, every run: the extracted text is the proof, the placeholder PDF
# only has to exist.
expect "a stub-read packet matches its record" 0 "the letter matches the record" \
  "${gate_env[@]}" "PACKET=$pkt" "PATH=$stub:$PATH" "PDF_TEXT=$work/text-good"
expect "a paragraph the PDF lost is refused" 1 "is in the record and not in the PDF" \
  "${gate_env[@]}" "PACKET=$pkt" "PATH=$stub:$PATH" "PDF_TEXT=$work/text-lost"
expect "an untagged letter PDF is refused" 1 "not tagged" \
  "${gate_env[@]}" "PACKET=$pkt" "PATH=$stub:$PATH" "PDF_TEXT=$work/text-good" "PDF_TAGGED=no"
expect "a packet without a letter PDF is cannot-tell" 2 "no anschreiben.pdf" \
  "${gate_env[@]}" "PACKET=$work/hollow"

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
  printf 'ok   cv-letter: %d cases (stub read-back; no real packet, so poppler parity is unproved here)\n' "${#EXPECTED[@]}"
else
  printf 'ok   cv-letter: %d cases, packet legs on %s\n' "${#EXPECTED[@]}" "$packet"
fi
