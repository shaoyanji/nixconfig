#!/usr/bin/env bash
# letter-record-check.sh — a letter the lane would send carries the four fields
# the template renders, and a built packet's PDF still says them.
#
# anschreiben.typ renders subject, salutation, paragraphs and closing, each with a
# default: a record missing one prints "Bewerbung" or "Mit freundlichen Grüßen"
# instead of failing, and a record with no paragraphs compiles to a letter with no
# body. The packet build checks the page count only, and the read-back that would
# catch the rest — letter-pdf-check.sh — is called from nowhere in this tree.
#
# Leg 1, the record: every record named here supplies those four fields, and no
# paragraph is blank. A blank block is a defect in a letter that gets attached.
# Leg 2, the packet: with PACKET=<dir> holding anschreiben.pdf, the PDF carries
# the record's own text and is tagged. With no PACKET the leg is skipped out loud,
# never reported as proved — this tree builds no packet, the lane does.
#
# Usage: letter-record-check.sh
#   RECORDS="a.json b.json"   records to check (default: the shape fixture the
#                             packet build ships, templates/example/letter.json)
#   PACKET=/tmp/packet        a built packet directory with anschreiben.pdf
#
# EXIT
#   0  every record is complete, and any packet given agrees with its record
#   1  a record the template would fill in, a blank paragraph, or a PDF that has
#      lost a paragraph, a string or its structure tag
#   2  cannot tell: no python3, an unreadable record, or a PACKET without a letter
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

example=modules/plugins/appflow/templates/example/letter.json
records=${RECORDS:-$example}
packet=${PACKET:-}

command -v python3 >/dev/null 2>&1 || {
  echo "letter-record: python3 missing" >&2
  exit 2
}

read -r -a list <<<"$records"
[ "${#list[@]}" -gt 0 ] || {
  echo "letter-record: RECORDS names no file" >&2
  exit 2
}
for record in "${list[@]}"; do
  [ -r "$record" ] || {
    echo "letter-record: cannot read $record" >&2
    exit 2
  }
done

problems=$(python3 - "${list[@]}" <<'PY'
import json
import sys

problems = []
for path in sys.argv[1:]:
    try:
        with open(path, encoding="utf-8") as fh:
            letter = json.load(fh)
    except (OSError, ValueError) as exc:
        problems.append(f"{path}: not a readable letter record ({exc})")
        continue
    if not isinstance(letter, dict):
        problems.append(f"{path}: the record is not an object")
        continue
    for key in ("subject", "salutation", "closing"):
        if not (letter.get(key) or "").strip():
            problems.append(
                f"{path}: no {key} — anschreiben.typ would print its own default"
            )
    paragraphs = [p for p in (letter.get("paragraphs") or []) if isinstance(p, str)]
    if not paragraphs:
        problems.append(f"{path}: no paragraphs — the letter would have no body")
    for i, paragraph in enumerate(paragraphs, 1):
        if not paragraph.strip():
            problems.append(f"{path}: paragraph {i} is blank")

print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
)
code=$?
if [ "$code" != 0 ]; then
  echo "letter-record: the record would not render as the operator wrote it" >&2
  printf '%s\n' "$problems" >&2
  exit 1
fi
echo "ok   record: ${#list[@]} record(s) carry subject, salutation, paragraphs and closing"

if [ -z "$packet" ]; then
  echo "skip packet: no PACKET given — no built letter to read back"
  exit 0
fi

pdf="$packet/anschreiben.pdf"
[ -f "$pdf" ] || {
  echo "letter-record: no anschreiben.pdf in $packet" >&2
  exit 2
}

record=${list[0]}
bash scripts/task/letter-pdf-check.sh --letter "$record" "$pdf" || exit $?
echo "ok   packet: $pdf matches $record"
