#!/usr/bin/env bash
# Fixture for the CV ATS read-back — scripts/task/cv-ats-check.sh --record, the leg
# every `matt-cv-*` derivation and `packet.nix` run against the PDF they just built.
#
# tests/cv-downloads covers the byte legs and reaches the read-back only through
# `--published`, so the assertions that decide whether a shipped CV is a document
# an ATS can read had never been seen to fire on their own. This stubs the two
# tools the gate shells out to — `pdftotext` for the text, `pdfinfo` for the tag —
# and drives each refusal:
#
#   a house-word heading (the `Selected projects` shape docs/cv-ats-compliance.md
#   prints), a heading the text lacks, sections out of reading order, a name moved
#   out of the first three lines, a work row and a contact the template dropped, an
#   untagged PDF, a line ending in a hyphen and continuing lowercase, and the
#   2026-11-27 defect the compound leg exists for: `Generation-Alter` arriving as
#   `GenerationAlter`, a word no parser matches. The other half of the contract is
#   driven as well: an input the tools cannot read — a PDF `pdfinfo` refuses, a
#   record or application that is not JSON, a record that is not an object — is a
#   cannot-tell (exit 2), never a defect in the document.
#
# The JSON Resume dialect is driven too, because the packet ships through the same
# read-back with `--application` supplying the language, and a section with no data
# must not be demanded. Its section set is computed from the record rather than
# fixed, so the direction that had no case is the other one: a section the record
# declares and the PDF never heads must be refused. Coverage is asserted both
# ways, as in tests/cv-links.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-ats-check.sh"

[ -r "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

stub="$work/bin"
texts="$work/text"
tags="$work/tags"
docs="$work/pdf"
mkdir -p "$stub" "$texts" "$tags" "$docs"

# `pdftotext -q PDF -` — the stub answers with the text the case wrote for that
# filename, so the gate's own reading-order and assertion code still runs.
cat >"$stub/pdftotext" <<'EOF'
#!/usr/bin/env bash
pdf=${*: -2:1}
name=$(basename "$pdf" .pdf)
[ -r "${PDFTEXT_DIR:?}/$name.txt" ] || exit 1
cat "${PDFTEXT_DIR:?}/$name.txt"
EOF

# `pdfinfo PDF` — `Tagged: no` when the case wrote a marker for that filename,
# because a structure tree is a compile flag and can vanish with no text change;
# `fail` exits non-zero, which is a document the tool never read.
cat >"$stub/pdfinfo" <<'EOF'
#!/usr/bin/env bash
name=$(basename "${*: -1}" .pdf)
if [ -r "${PDFINFO_DIR:?}/$name" ]; then
  case "$(cat "${PDFINFO_DIR:?}/$name")" in
    no)
      printf 'Tagged:          no\n'
      exit 0
      ;;
    fail)
      echo "Syntax Error: Couldn't find trailer dictionary" >&2
      exit 1
      ;;
  esac
fi
printf 'Tagged:          yes\n'
EOF
chmod +x "$stub/pdftotext" "$stub/pdfinfo"

EXPECTED=(
  "a clean site payload reads back"
  "a house-word heading is refused"
  "a heading the text lacks is refused"
  "sections out of reading order are refused"
  "a name moved out of the first three lines is refused"
  "a work row the template dropped is refused"
  "a contact the PDF does not print is refused"
  "an untagged PDF is refused"
  "a line ending in a hyphen and continuing lowercase is refused"
  "a compound that arrives glued is refused"
  "a compound that arrives whole passes"
  "a clean JSON Resume reads back with --application"
  "a JSON Resume lacking a declared section is refused"
  "a PDF pdfinfo cannot read cannot tell"
  "a record that is not JSON cannot tell"
  "a record that is not an object cannot tell"
  "an application that is not JSON cannot tell"
  "a JSON Resume with no language cannot tell"
  "a record the run cannot read cannot tell"
  "a PDF the run cannot read cannot tell"
)

ran=()
failed=0
code=0

site_record() { # FILE LABELS_PROJECTS
  cat >"$1" <<EOF
{"profile":{"name":"Claude Fixture","title":"Platform Engineer","handle":"fixture.test",
"location":"Berlin · remote (CET)","bio":"Fixture bio."},
"labels":{"experience":"Experience","projects":"$2","education":"Education","skills":"Skills","languages":"Languages"},
"work":[{"title":"Senior Engineer","role":"Gate Lane","period":"2024–","highlights":["Built the fixture."]}],
"projects":[{"name":"Fixture Project","period":"2025","summary":"A fixture."}],
"education":[{"school":"Fixture University","degree":"MSc","period":"2019"}],
"stack":[{"category":"Nix","items":["NixOS"]}]}
EOF
}

site_text() { # FILE — the text a truthful site payload extracts to
  cat >"$1" <<'EOF'
Claude Fixture
Platform Engineer
fixture.test
Berlin
Experience
Senior Engineer
Gate Lane
Projects
Fixture Project
Education
Fixture University
MSc
Skills
Nix
Languages
German
EOF
}

resume_record() { # FILE
  cat >"$1" <<'EOF'
{"basics":{"name":"Claude Fixture","label":"Platform Engineer","email":"claude@fixture.test",
"location":{"city":"Berlin"}},
"work":[{"name":"Gate Lane","position":"Senior Engineer","highlights":["Built the fixture."]}],
"projects":[{"name":"Fixture Project","entity":"Fixture Org","highlights":["Shipped."]}],
"education":[{"institution":"Fixture University","studyType":"MSc","area":"Computer Science"}],
"skills":[{"name":"Nix","keywords":["NixOS"]}],
"languages":[{"language":"German","fluency":"Native"}]}
EOF
}

resume_text() { # FILE
  cat >"$1" <<'EOF'
Claude Fixture
Platform Engineer
claude@fixture.test
Berlin
Experience
Senior Engineer
Gate Lane
Projects
Fixture Project
Education
Fixture University
MSc
Computer Science
Skills
Nix
Languages
German
Native
EOF
}

# read_back <doc> <args...> — one invocation of the gate with the stubs in front.
read_back() {
  local doc=$1
  shift
  code=0
  env "PATH=$stub:$PATH" "PDFTEXT_DIR=$texts" "PDFINFO_DIR=$tags" \
    bash "$gate" "$@" >"$work/out" 2>"$work/err" || code=$?
  ran+=("$doc")
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && tail -4 "$work/out" | sed 's/^/  out: /' >&2
  [ -s "$work/err" ] && tail -4 "$work/err" | sed 's/^/  err: /' >&2
  failed=1
}

expect() { # case want needle...
  local case=$1 want=$2
  shift 2
  if [ "$code" != "$want" ]; then
    fail "$case" "exit $code, expected $want"
    return
  fi
  local needle
  for needle in "$@"; do
    grep -qF -- "$needle" "$work/out" "$work/err" || fail "$case" "nothing names \"$needle\""
  done
}

site_record "$work/cv.json" "Projects"
site_text "$texts/cv.txt"
# The gate only asks that each PDF exists; what it extracts is the stub's answer.
for name in cv house missing-doc order-doc footer-doc dropped-doc nocontact-doc untagged \
  hyphen-doc glued-doc whole-doc resume nohead-doc unreadable; do
  : >"$docs/$name.pdf"
done
read_back "a clean site payload reads back" --record "$work/cv.json" "$docs/cv.pdf"
expect "a clean site payload reads back" 0 "ok   headings in reading order" "matches the record"

# The docs' own example: a house variant of the standard word, printed because the
# template read the record's label. Both the record's label and the heading line
# fail, and each is named as itself.
site_record "$work/house.json" "Selected projects"
sed 's/^Projects$/Selected projects/' "$texts/cv.txt" >"$texts/house.txt"
read_back "a house-word heading is refused" --record "$work/house.json" "$docs/house.pdf"
expect "a house-word heading is refused" 1 \
  "the record's 'projects' heading is 'Selected projects'; the ATS word is 'Projects'" \
  "heading 'Projects' is not a line"

grep -v '^Skills$' "$texts/cv.txt" >"$texts/missing-doc.txt"
site_record "$work/missing.json" "Projects"
read_back "a heading the text lacks is refused" --record "$work/missing.json" "$docs/missing-doc.pdf"
expect "a heading the text lacks is refused" 1 "heading 'Skills' is not a line of the extracted text"

# Education printed above Projects: an ATS reads sections by the order it finds
# them, so the document's sections are not the record's.
awk '
  /^Projects$/ { print "Education"; print "Fixture University"; print "MSc"; print; next }
  /^Education$/ || /^Fixture University$/ || /^MSc$/ { next }
  { print }
' "$texts/cv.txt" >"$texts/order-doc.txt"
read_back "sections out of reading order are refused" --record "$work/cv.json" "$docs/order-doc.pdf"
expect "sections out of reading order are refused" 1 "is read before"

# A footer, a second column, or a template change that prints the name later: the
# text is all there, and the first three lines are what a parser uses.
{ grep -v '^Claude Fixture$' "$texts/cv.txt"; printf 'Claude Fixture\n'; } >"$texts/footer-doc.txt"
read_back "a name moved out of the first three lines is refused" --record "$work/cv.json" "$docs/footer-doc.pdf"
expect "a name moved out of the first three lines is refused" 1 \
  "is not in the first three extracted lines"

grep -v '^Gate Lane$' "$texts/cv.txt" >"$texts/dropped-doc.txt"
read_back "a work row the template dropped is refused" --record "$work/cv.json" "$docs/dropped-doc.pdf"
expect "a work row the template dropped is refused" 1 "work role 'Gate Lane' is in the record and not in the PDF"

grep -v '^fixture.test$' "$texts/cv.txt" >"$texts/nocontact-doc.txt"
read_back "a contact the PDF does not print is refused" --record "$work/cv.json" "$docs/nocontact-doc.pdf"
expect "a contact the PDF does not print is refused" 1 "contact 'fixture.test' is in the record and not in the PDF"

cp "$texts/cv.txt" "$texts/untagged.txt"
printf no >"$tags/untagged"
read_back "an untagged PDF is refused" --record "$work/cv.json" "$docs/untagged.pdf"
expect "an untagged PDF is refused" 1 "the PDF is not tagged (Tagged: no)"
rm -f "$tags/untagged"

# The site's German CVs keep the typographic break, so the line-end assertion is
# the one that still has to fire there.
awk '/^Nix$/{print; print "Nix-Entwicklungs-"; print "umgebung bauen"; next} {print}' \
  "$texts/cv.txt" >"$texts/hyphen-doc.txt"
read_back "a line ending in a hyphen and continuing lowercase is refused" \
  --record "$work/cv.json" "$docs/hyphen-doc.pdf"
expect "a line ending in a hyphen and continuing lowercase is refused" 1 \
  "a line ends in a hyphen and continues lowercase"

# 2026-11-27: the packet's `Generation-Alter` arrived as `GenerationAlter`, and the
# lowercase-only assertion could not see it because `Alter` is capitalised. The
# compound is in a stack item — a printed field that no parity assertion covers —
# so only the compound leg can fail this case.
site_record "$work/compound.json" "Projects"
sed -i 's/"items":\["NixOS"\]/"items":["Generation-Alter"]/' "$work/compound.json"
awk '/^Nix$/{print; print "GenerationAlter"; next} {print}' "$texts/cv.txt" >"$texts/glued-doc.txt"
read_back "a compound that arrives glued is refused" --record "$work/compound.json" "$docs/glued-doc.pdf"
expect "a compound that arrives glued is refused" 1 \
  "the record's 'Generation-Alter' is not in the extracted text"

awk '/^Nix$/{print; print "Generation-Alter"; next} {print}' "$texts/cv.txt" >"$texts/whole-doc.txt"
read_back "a compound that arrives whole passes" --record "$work/compound.json" "$docs/whole-doc.pdf"
expect "a compound that arrives whole passes" 0 "matches the record"

resume_record "$work/resume.json"
resume_text "$texts/resume.txt"
printf '{"language":"en"}\n' >"$work/application.json"
read_back "a clean JSON Resume reads back with --application" \
  --record "$work/resume.json" --application "$work/application.json" "$docs/resume.pdf"
expect "a clean JSON Resume reads back with --application" 0 \
  "1 work entries" "Experience, Projects, Education, Skills, Languages" "matches the record"

# The packet builds its section list from the record, so a CV that prints the rows
# of a section and not its heading is the defect only this dialect can have: the
# site payload always carries all five labels. Every row stays in the text, so the
# heading is the one thing that can fail this case.
grep -v '^Education$' "$texts/resume.txt" >"$texts/nohead-doc.txt"
read_back "a JSON Resume lacking a declared section is refused" \
  --record "$work/resume.json" --application "$work/application.json" "$docs/nohead-doc.pdf"
expect "a JSON Resume lacking a declared section is refused" 1 \
  "heading 'Education' is not a line of the extracted text"

# A JSON Resume carries no language, so without --application the dialect cannot
# tell whether the headings are the ones an ATS knows.
read_back "a JSON Resume with no language cannot tell" --record "$work/resume.json" "$docs/resume.pdf"
expect "a JSON Resume with no language cannot tell" 2 "carries no language"

read_back "a record the run cannot read cannot tell" --record "$work/nope.json" "$docs/cv.pdf"
expect "a record the run cannot read cannot tell" 2 "no record (usage:"; 

read_back "a PDF the run cannot read cannot tell" --record "$work/cv.json" "$work/nope.pdf"
expect "a PDF the run cannot read cannot tell" 2 "no PDF (usage:"

# poppler refusing the file is not a property of the document. `pdfinfo` exits 1 on
# an empty, truncated or permission-denied PDF and prints no `Tagged:` line, and the
# read-back used to call that `Tagged: no`: a FAIL naming a structure tree it never
# saw, counted as a defect in `--published` where every other unreadable input is a
# cannot-tell. The text leg answered, so only this one can fail the case.
cp "$texts/cv.txt" "$texts/unreadable.txt"
printf fail >"$tags/unreadable"
read_back "a PDF pdfinfo cannot read cannot tell" --record "$work/cv.json" "$docs/unreadable.pdf"
expect "a PDF pdfinfo cannot read cannot tell" 2 \
  "pdfinfo could not read" "cannot tell whether it is tagged"
rm -f "$tags/unreadable"

# The record is written by the build, so a half-written one is a "cannot tell"
# rather than a defect in the CV: without the guard the traceback exited 1, which
# `--published` reads as a published CV failing its own read-back.
printf '{"profile": ' >"$work/broken.json"
read_back "a record that is not JSON cannot tell" --record "$work/broken.json" "$docs/cv.pdf"
expect "a record that is not JSON cannot tell" 2 "the record" "cannot be read as JSON"

printf '[]\n' >"$work/list.json"
read_back "a record that is not an object cannot tell" --record "$work/list.json" "$docs/cv.pdf"
expect "a record that is not an object cannot tell" 2 "is not a JSON object"

printf '{"language":\n' >"$work/badapp.json"
read_back "an application that is not JSON cannot tell" \
  --record "$work/resume.json" --application "$work/badapp.json" "$docs/resume.pdf"
expect "an application that is not JSON cannot tell" 2 "the application" "cannot be read as JSON"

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
  echo "cv-ats: fixture failed" >&2
  exit 1
fi
printf 'ok   cv-ats: %d cases, pdftotext and pdfinfo stubbed (no build, no poppler)\n' "${#EXPECTED[@]}"
