#!/usr/bin/env bash
# Regression fixture for the CV-PDF link gate (scripts/task/site-links.sh).
#
# That gate runs inside the `matt-site` derivation, so a defect in it either ships
# or blocks every deploy. This is its fail-fast copy, and `checks:quick` runs it.
# The passing cases are the shapes the live site emits: two CVs linked from the
# root, a `../cv-de.pdf` relative link from `/de/`, and a fragment on a PDF
# anchor. The failing cases are every assertion the gate makes — an anchor that
# lost `download` (including one whose only such word is an attribute spelled
# `downloads`), a PDF no page links, a required PDF that was not shipped, a dead
# internal href, and a PDF anchor aimed at a file that does not exist, where the
# attribute must not excuse the dead target. A dead link and an anchor that lost
# `download` are carried again in a single-quoted and a bare value: the gate read
# double quotes only, so those two assertions were silent for two of HTML's three
# quoting forms.
#
# The historical red is `986a59b4^`: that build installed `cv-energy.pdf` and
# `cv-energy-de.pdf` while no page linked them, so both were reachable only by
# guessing the filename. The fixture derives the shipped filenames from that
# commit, proves both tailored CVs are named as orphans, then proves the linked
# shape `986a59b4` shipped passes.
#
# The `--gap` pre-flight is exercised on both sides too: it passes a site whose
# anchors lost `download` (which is not its question), and fails on an unlinked
# PDF, an unshipped required PDF and a dead target.
#
# Coverage is asserted both ways: a case listed below that stops running, or one
# that runs without being listed, fails the fixture, so deleting an assertion
# cannot silently shrink the set.
#
# Exit: 0 every case behaves, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-links.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}

expected="two linked CVs pass
a ../ relative link passes
a fragment on a PDF anchor passes
a directory index without a trailing slash passes
a protocol-relative src is another origin
an anchor without download fails
a word merely containing download fails
an unlinked PDF fails
the real 986a59b4^ energy CV orphan fails
the real 986a59b4^ German energy CV orphan fails
the 986a59b4 linked tailored CVs pass
a required PDF that was not shipped fails
a dead internal link fails
a PDF anchor to a missing file fails
a gap check passes on a linked site
a gap check ignores a missing download attribute
a gap check fails on an unlinked PDF
a gap check fails on a required PDF not shipped
a gap check fails on a dead target
a single-quoted dead link fails
a single-quoted anchor without download fails
a bare href that resolves nowhere fails
a percent-encoded link to a real file passes
a percent-encoded href that decodes to nothing fails"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
site="$tmp/site"

# Read the mistake and its fix out of history before seeding anything. The PDF
# list comes from the parent commit's own installs; the `cvTunedHref` half must
# be absent there and present in the fix, or this is not replaying the orphan
# that shipped.
past_module="$tmp/matt-site-986a59b4-parent.nix"
fixed_module="$tmp/matt-site-986a59b4.nix"
fixed_shell="$tmp/matt-shell-986a59b4.html"
git show 986a59b4^:lib/matt-site.nix >"$past_module" 2>/dev/null || {
  echo "fixture: cannot read 986a59b4^:lib/matt-site.nix" >&2
  exit 2
}
git show 986a59b4:lib/matt-site.nix >"$fixed_module" 2>/dev/null || {
  echo "fixture: cannot read 986a59b4:lib/matt-site.nix" >&2
  exit 2
}
git show 986a59b4:lib/matt/shell.html >"$fixed_shell" 2>/dev/null || {
  echo "fixture: cannot read 986a59b4:lib/matt/shell.html" >&2
  exit 2
}
past_pdfs=$(sed -n 's|.*\$out/\(cv[^[:space:]]*\.pdf\).*|\1|p' "$past_module" | sort -u)
expected_past_pdfs='cv-de.pdf
cv-energy-de.pdf
cv-energy.pdf
cv.pdf'
[ "$past_pdfs" = "$expected_past_pdfs" ] || {
  echo "fixture: 986a59b4^ installed unexpected PDFs:" >&2
  printf '%s\n' "$past_pdfs" >&2
  exit 2
}
mapfile -t past_pdf_list <<<"$past_pdfs"
if grep -q 'cvTunedHref' "$past_module"; then
  echo "fixture: 986a59b4^ already links the tailored CVs" >&2
  exit 2
fi
grep -q 'cvTunedHref' "$fixed_module" || {
  echo "fixture: 986a59b4 does not carry cvTunedHref" >&2
  exit 2
}
grep -q '{{cvTunedHref}}' "$fixed_shell" || {
  echo "fixture: 986a59b4's shell does not render cvTunedHref" >&2
  exit 2
}

reset() {
  rm -rf "$site"
  mkdir -p "$site"
}

# Each case ships exactly the PDFs it links: a second CV in the artifact that the
# case does not link is an orphan, and the gate would fail it for that instead.
pdf() {
  mkdir -p "$site/$(dirname "$1")"
  printf '%%PDF-1.7\nfixture\n' >"$site/$1"
}

# The artifact shape at 986a59b4^: every PDF the build installed, with each
# locale's home linking only its full CV. `linked` adds the two anchors the fix
# commit added, so the same filenames pass rather than a merely smaller set.
past_shape() { # unlinked|linked
  local p
  reset
  for p in "${past_pdf_list[@]}"; do
    pdf "$p"
  done
  mkdir -p "$site/de"
  if [ "$1" = linked ]; then
    printf '%s\n' '<a class="cv" href="../cv-de.pdf" download>Lebenslauf</a>
<a class="cv tuned" href="../cv-energy-de.pdf" download>Energie-Lebenslauf</a>' >"$site/de/index.html"
  else
    printf '%s\n' '<a class="cv" href="../cv-de.pdf" download>Lebenslauf</a>' >"$site/de/index.html"
  fi
}

fail=0
cases=0
ran=()
mode=""
check() { # name page html want_rc needle [required PDF...]
  local name="$1" page="$2" html="$3" want="$4" needle="$5"
  shift 5
  local out rc
  cases=$((cases + 1))
  ran+=("$name")
  mkdir -p "$site/$(dirname "$page")"
  printf '%s\n' "$html" >"$site/$page"
  out="$(bash "$gate" ${mode:+"$mode"} "$site" "$@" 2>&1)"
  rc=$?
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$out" ; then
    echo "FAIL ${name}: output lacks '${needle}'"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
}

reset
pdf cv.pdf
pdf cv-de.pdf
check "two linked CVs pass" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>
<a class="cv" href="cv-de.pdf" download>Lebenslauf</a>' \
  0 "all 2 PDFs are linked" cv.pdf cv-de.pdf

reset
pdf cv-de.pdf
check "a ../ relative link passes" de/index.html \
  '<a class="cv" href="../cv-de.pdf" download>Lebenslauf</a>' \
  0 "every internal link resolves" cv-de.pdf

reset
pdf cv.pdf
check "a fragment on a PDF anchor passes" index.html \
  '<a class="cv" href="cv.pdf#page=1" download>CV</a>' \
  0 "all 1 PDF anchors download" cv.pdf

reset
pdf cv.pdf
mkdir -p "$site/de"
printf '%s\n' '<a class="cv" href="../cv.pdf" download>CV</a>' >"$site/de/index.html"
check "a directory index without a trailing slash passes" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>
<a href="/de">Deutsch</a>' \
  0 "every internal link resolves" cv.pdf

reset
pdf cv.pdf
check "a protocol-relative src is another origin" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>
<script src="//cdn.example.com/x.js"></script>' \
  0 "every internal link resolves" cv.pdf

reset
pdf cv.pdf
check "an anchor without download fails" index.html \
  '<a class="cv" href="cv.pdf">CV</a>' \
  1 "has no download attribute" cv.pdf

reset
pdf cv.pdf
check "a word merely containing download fails" index.html \
  '<a class="cv" href="cv.pdf" data-note="downloads">CV</a>' \
  1 "has no download attribute" cv.pdf

reset
pdf cv.pdf
check "an unlinked PDF fails" index.html \
  '<p>nothing links the CV</p>' \
  1 "no page links cv.pdf" cv.pdf

# 986a59b4^ installed both tailored energy CVs, but only the full CV anchors
# existed. The first red is the English orphan, the second the German one; both
# must be named rather than folded into one count.
past_shape unlinked
check "the real 986a59b4^ energy CV orphan fails" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>' \
  1 "no page links cv-energy.pdf" "${past_pdf_list[@]}"

past_shape unlinked
check "the real 986a59b4^ German energy CV orphan fails" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>' \
  1 "no page links cv-energy-de.pdf" "${past_pdf_list[@]}"

# The fix commit added the tailored link beside the full one in both locales.
# The same four filenames then pass, so the red above is the missing link rather
# than the presence of a tailored PDF itself.
past_shape linked
check "the 986a59b4 linked tailored CVs pass" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>
<a class="cv tuned" href="cv-energy.pdf" download>Energy CV</a>' \
  0 "all 4 PDFs are linked" "${past_pdf_list[@]}"

reset
pdf cv.pdf
check "a required PDF that was not shipped fails" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>' \
  1 "required PDF not shipped cv-de.pdf" cv.pdf cv-de.pdf

reset
pdf cv.pdf
check "a dead internal link fails" index.html \
  '<a class="cv" href="cv-missing.pdf" download>CV</a>' \
  1 "broken" cv.pdf

reset
pdf cv.pdf
check "a PDF anchor to a missing file fails" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>
<a href="work/nonexistent/">case study</a>' \
  1 "broken" cv.pdf

reset
pdf cv.pdf
pdf cv-de.pdf
mode=--gap
check "a gap check passes on a linked site" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>
<a class="cv" href="cv-de.pdf" download>Lebenslauf</a>' \
  0 "no gaps" cv.pdf cv-de.pdf
mode=""

reset
pdf cv.pdf
mode=--gap
check "a gap check ignores a missing download attribute" index.html \
  '<a class="cv" href="cv.pdf">CV</a>' \
  0 "no gaps" cv.pdf
mode=""

reset
pdf cv.pdf
mode=--gap
check "a gap check fails on an unlinked PDF" index.html \
  '<p>nothing links the CV</p>' \
  1 "no page links cv.pdf" cv.pdf
mode=""

reset
pdf cv.pdf
mode=--gap
check "a gap check fails on a required PDF not shipped" index.html \
  '<a class="cv" href="cv.pdf" download>CV</a>' \
  1 "required PDF not shipped cv-de.pdf" cv.pdf cv-de.pdf
mode=""

reset
pdf cv.pdf
mode=--gap
check "a gap check fails on a dead target" index.html \
  '<a class="cv" href="cv-missing.pdf" download>CV</a>' \
  1 "broken" cv.pdf
mode=""

# A single-quoted value is valid HTML; the gate read double quotes only, so the
# link was not walked at all and a dead target read as a clean site.
reset
check "a single-quoted dead link fails" index.html \
  "<a href='/work/none/'>case study</a>" \
  1 "broken"

# Same blind spot on the anchor pass: the one rule that catches a PDF that would
# navigate instead of download.
reset
pdf cv.pdf
check "a single-quoted anchor without download fails" index.html \
  "<a href='cv.pdf'>CV</a>" \
  1 "has no download attribute" cv.pdf

# And the third form HTML allows, an unquoted value.
reset
check "a bare href that resolves nowhere fails" index.html \
  '<a href=work/none/ download>case study</a>' \
  1 "broken"

# A browser asks for `cv%20de.pdf` and the host decodes it to `cv de.pdf`; the
# gate resolved the escape literally, so a live link to a file with a space in
# its name was reported broken, and the same rule that lists a PDF as linked
# recorded a name no file has. Both sides of that are seeded: the valid escape
# passes and still counts the PDF as linked, and an escape that decodes to
# nothing is a broken link rather than a clean one.
reset
pdf "cv de.pdf"
check "a percent-encoded link to a real file passes" index.html \
  '<a class="cv" href="cv%20de.pdf" download>CV</a>' \
  0 "all 1 PDFs are linked" "cv de.pdf"

reset
pdf cv.pdf
check "a percent-encoded href that decodes to nothing fails" index.html \
  '<a href="work%20none/index.html">case study</a>
<a class="cv" href="cv.pdf" download>CV</a>' \
  1 "FAIL index.html: work%20none/index.html" cv.pdf

for name in "${ran[@]}"; do
  grep -qxF -- "$name" <<<"$expected" || { echo "FAIL unlisted case: ${name}"; fail=1; }
done
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$(printf '%s\n' "${ran[@]}")" || { echo "FAIL case never ran: ${name}"; fail=1; }
done <<<"$expected"

echo "site-links fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
