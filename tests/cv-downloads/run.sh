#!/usr/bin/env bash
# Regression fixture for the CV download gate's byte leg
# (scripts/task/cv-ats-check.sh --bytes, the comparison `checks:cv:published` runs
# before it reads each PDF back).
#
# A gate that cannot fail is no gate. The drift this catches is the one measured on
# 2026-11-28: the blog served six PDFs a build behind the artifact while every other
# CV gate was green, and `checks:site:published` reported it as "6 of 28 files",
# naming no document. So the served bytes are the fixture's input — a loopback
# server over a temp tree, and a build directory whose only difference is one byte.
#
# No build budget and no real network: the PDFs are fixture bytes because the leg
# compares hashes. The read-back leg is driven here too, with `pdftotext` and
# `pdfinfo` stubbed on PATH: what has to hold is that the gate reads the *served*
# copy back and names the document when that copy no longer says what its record
# says, not that poppler works. The cases are the answers the two legs have — six
# matching PDFs pass, one changed byte or one unserved PDF fails by name, a
# published CV with no record fails, a clean published set reads back, a served CV
# that matches the bytes and fails its read-back is named as a defect, and a build
# with no PDFs at all is a cannot-tell rather than a pass.
#
# Coverage is asserted both ways, so deleting a case cannot silently shrink it.
#
# Exit: 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-ats-check.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}
for tool in curl python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

expected="six matching PDFs pass
one changed byte fails by name
a PDF the host does not serve fails
a build CV with no record fails by name
a published set that reads back clean passes
a served CV that matches the bytes and fails the read-back is named
a build with no PDFs cannot tell"

tmp="$(mktemp -d)"
pid=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

served="$tmp/served"
build="$tmp/build"
mkdir -p "$served" "$build"
six="cv.pdf cv-de.pdf cv-energy.pdf cv-energy-de.pdf cv-software.pdf cv-software-de.pdf"
for f in $six; do
  printf '%%PDF-1.7\nfixture %s\n' "$f" >"$build/$f"
  cp "$build/$f" "$served/$f"
done

# A real HTTP response, not a file path handed to `cmp`: the gate fetches what a
# reader downloads, so a 404 has to look like one.
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
(cd "$served" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
pid=$!
base="http://127.0.0.1:$port"
ready=""
for _ in $(seq 1 100); do
  if curl -fsS -o /dev/null --max-time 1 "$base/cv.pdf" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ -n "$ready" ] || {
  echo "fixture: the loopback server never answered on $port" >&2
  exit 2
}

fail=0
cases=0
ran=()
judge() { # name want_rc out rc needle...
  local name="$1" want="$2" out="$3" rc="$4" needle missing=""
  shift 4
  cases=$((cases + 1))
  ran+=("$name")
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  for needle in "$@"; do
    grep -qF -- "$needle" <<<"$out" || missing+=" '$needle'"
  done
  if [ -n "$missing" ]; then
    echo "FAIL ${name}: output lacks${missing}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

run() { # name want_rc needle... — the byte leg
  local name="$1" want="$2" out rc
  out="$(BUILD="$build" URL="$base" bash "$gate" --bytes 2>&1)"
  rc=$?
  judge "$name" "$want" "$out" "$rc" "${@:3}"
}

run "six matching PDFs pass" 0 "6 CV(s)"

printf 'one changed byte\n' >>"$served/cv-energy.pdf"
run "one changed byte fails by name" 1 "cv-energy.pdf differs"
cp "$build/cv-energy.pdf" "$served/cv-energy.pdf"

rm -f "$served/cv-software.pdf"
run "a PDF the host does not serve fails" 1 "cv-software.pdf is not served"
cp "$build/cv-software.pdf" "$served/cv-software.pdf"

# The set leg: `--published` derives its CVs from the records, so a document the
# build publishes with no record is never fetched or read back. That is how a new
# variant ships unaudited — the failure is silence, not drift.
recs="$tmp/records"
mkdir -p "$recs"
for f in $six; do
  printf '{}\n' >"$recs/${f%.pdf}.json"
done
printf '%%PDF-1.7\nfixture extra\n' >"$build/cv-extra.pdf"
cp "$build/cv-extra.pdf" "$served/cv-extra.pdf"
name="a build CV with no record fails by name"
cases=$((cases + 1))
ran+=("$name")
out="$(BUILD="$build" RECORDS="$recs" URL="$base" bash "$gate" --published 2>&1)"
rc=$?
if [ "$rc" != 1 ]; then
  echo "FAIL ${name}: exit ${rc}, want 1"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
elif ! grep -qF -- 'cv-extra.pdf is published by this build and has no record' <<<"$out" ; then
  echo "FAIL ${name}: the unrecorded CV is not named"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
else
  echo "ok   ${name} (exit ${rc})"
fi
rm -f "$build/cv-extra.pdf" "$served/cv-extra.pdf"

# The read-back leg. `--published` fetches each record's PDF, compares it with the
# build, and runs the record check on the *served* bytes — the property a byte
# comparison cannot see, since the served file can be the build's exact bytes and
# still print a heading no parser matches. poppler is stubbed so the fixture says
# what each PDF extracts to; the gate's own read-back code still runs.
texts="$tmp/text"
bin="$tmp/bin"
recs_ok="$tmp/records-ok"
mkdir -p "$texts" "$bin" "$recs_ok"
good_text() {
  cat <<'EOF'
Claude Fixture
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
five_labels='{"experience":"Experience","projects":"Projects","education":"Education","skills":"Skills","languages":"Languages"}'
for f in $six; do
  good_text >"$texts/${f%.pdf}.txt"
  printf '{"profile":{"name":"Claude Fixture","handle":"fixture.test","location":"Berlin"},"labels":%s,"work":[{"title":"Senior Engineer","role":"Gate Lane"}],"education":[{"school":"Fixture University","degree":"MSc"}],"projects":[{"name":"Fixture Project"}],"stack":[{"category":"Nix"}]}\n' \
    "$five_labels" >"$recs_ok/${f%.pdf}.json"
done

cat >"$bin/pdftotext" <<'EOF'
#!/usr/bin/env bash
pdf=${*: -2:1}
cat "${PDFTEXT_DIR:?}/$(basename "$pdf" .pdf).txt"
EOF
cat >"$bin/pdfinfo" <<'EOF'
#!/usr/bin/env bash
echo "Tagged:          yes"
EOF
chmod +x "$bin/pdftotext" "$bin/pdfinfo"

run_pub() { # name want_rc needle... — the published leg, read-back included
  local name="$1" want="$2" out rc
  out="$(BUILD="$build" RECORDS="$recs_ok" URL="$base" PDFTEXT_DIR="$texts" \
    PATH="$bin:$PATH" bash "$gate" --published 2>&1)"
  rc=$?
  judge "$name" "$want" "$out" "$rc" "${@:3}"
}

run_pub "a published set that reads back clean passes" 0 "6 CV(s)" "pass the read-back"

# Same bytes, one heading gone from the text: an ATS matches the word, so this is
# the document being unreadable while every hash agrees. The gate has to attribute
# it to the CV, not to "1 of 28 files".
good_text | grep -v '^Skills$' >"$texts/cv-energy.txt"
run_pub "a served CV that matches the bytes and fails the read-back is named" 1 \
  "heading 'Skills' is not a line" \
  "cv-energy.pdf is that build byte for byte and fails the read-back"
good_text >"$texts/cv-energy.txt"

empty="$tmp/empty"
mkdir -p "$empty"
saved_build="$build"
build="$empty"
run "a build with no PDFs cannot tell" 2 "carries no PDF"
build="$saved_build"

for name in "${ran[@]}"; do
  grep -qxF -- "$name" <<<"$expected" || {
    echo "FAIL unlisted case: ${name}"
    fail=1
  }
done
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$(printf '%s\n' "${ran[@]}")" || {
    echo "FAIL case never ran: ${name}"
    fail=1
  }
done <<<"$expected"

echo "cv-downloads fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
