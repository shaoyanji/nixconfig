#!/usr/bin/env bash
# Fixture for scripts/task/cv-blog-check.sh — the blog publishes this build's CVs.
#
# The drift this reproduces is the one measured on 2026-11-28: the blog served six
# PDFs a build behind the artifact while every other CV gate was green, because
# nothing here was ever run from the check surface. The fixture keeps the real
# artifact and builds the two sides around it — a checkout's `assets/files` and a
# built `_site` — so no Jekyll run and no build budget is spent:
#
#   - every copy matches the build's bytes: passes;
#   - one copy one byte behind: refused, naming the file and both hashes;
#   - a CV the build carries and the checkout never copied: refused, naming the
#     direction nobody notices (a new variant that is simply invisible);
#   - an anchor without `download`: refused, because GitHub Pages navigates to a
#     PDF inline instead of downloading it — including when the word is only in a
#     title, and not when a `>` inside another value hid the attribute;
#   - no checkout on this host: cannot tell.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-blog-check.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

[ -r "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}
command -v nix python3 >/dev/null 2>&1 || {
  echo "fixture: nix and python3 are required" >&2
  exit 2
}

artifact=$( cd "$repo" && nix eval --raw .#sites.matt-site.outPath 2>"$work/eval.err" ) || {
  echo "fixture: could not evaluate .#sites.matt-site.outPath" >&2
  sed -n '1,3p' "$work/eval.err" >&2
  exit 2
}
[ -d "$artifact" ] || {
  echo "fixture: $artifact is not built — run task matt:build (a fixture spends no build budget)" >&2
  exit 2
}

mapfile -t pdfs < <(cd "$artifact" && ls *.pdf)
[ "${#pdfs[@]}" -ge 2 ] || {
  echo "fixture: $artifact carries fewer than two CVs" >&2
  exit 2
}

EXPECTED=(
  "the checkout publishes this build and passes"
  "a copy a build behind is refused"
  "a CV the build carries and the checkout omits is refused"
  "an anchor without download is refused"
  "a single-quoted anchor with download passes"
  "a single-quoted anchor without download is refused"
  "a title that mentions download is refused"
  "a download attribute past a > in a value passes"
  "no checkout is cannot-tell"
)

ran=()
failed=0
code=0

# surface <dir> — a checkout's assets/files plus a built _site that links them.
surface() {
  local dir=$1
  mkdir -p "$dir/assets/files" "$dir/_site/assets/files"
  local name
  for name in "${pdfs[@]}"; do
    cp "$artifact/$name" "$dir/assets/files/$name"
    cp "$artifact/$name" "$dir/_site/assets/files/$name"
  done
  # A store path is read-only, and the stale case rewrites a copy.
  chmod -R u+w "$dir"
  python3 - "$dir/_site/index.html" "${pdfs[@]}" <<'PY'
import sys

path, names = sys.argv[1], sys.argv[2:]
anchors = "\n".join(
    f'<a href="/assets/files/{n}" download>{n}</a>' for n in names
)
with open(path, "w", encoding="utf-8") as fh:
    fh.write("<!doctype html><html><body>\n%s\n</body></html>\n" % anchors)
PY
}

run() { # CASE BLOG_REPO [SITE]
  local case=$1
  shift
  ran+=("$case")
  code=0
  BLOG_REPO="$1" ARTIFACT="$artifact" SITE="${2:-}" bash "$gate" >"$work/out" 2>"$work/err" || code=$?
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -s "$work/out" ] && printf '  stdout: %s\n' "$(head -c 400 "$work/out")" >&2
  [ -s "$work/err" ] && printf '  stderr: %s\n' "$(head -c 400 "$work/err")" >&2
  failed=1
}

surface "$work/good"
run "the checkout publishes this build and passes" "$work/good" "$work/good/_site"
if [ "$code" != 0 ]; then
  fail "the checkout publishes this build and passes" "exit $code, expected 0"
fi

surface "$work/stale"
python3 - "$work/stale/assets/files/${pdfs[0]}" <<'PY'
import sys

path = sys.argv[1]
with open(path, "r+b") as fh:
    fh.seek(0, 2)
    fh.write(b"\n")
PY
run "a copy a build behind is refused" "$work/stale" "$work/stale/_site"
if [ "$code" != 1 ]; then
  fail "a copy a build behind is refused" "exit $code, expected 1"
elif ! grep -qF 'is a different build' "$work/out"; then
  fail "a copy a build behind is refused" "the stale copy is not named"
fi

surface "$work/omitted"
rm -f "$work/omitted/assets/files/${pdfs[0]}" "$work/omitted/_site/assets/files/${pdfs[0]}"
run "a CV the build carries and the checkout omits is refused" "$work/omitted" "$work/omitted/_site"
if [ "$code" != 1 ]; then
  fail "a CV the build carries and the checkout omits is refused" "exit $code, expected 1"
elif ! grep -qF 'is built here but the checkout does not publish it' "$work/out"; then
  fail "a CV the build carries and the checkout omits is refused" "the omitted CV is not named"
fi

surface "$work/noref"
python3 - "$work/noref/_site/index.html" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(" download>", ">", 1))
PY
run "an anchor without download is refused" "$work/noref" "$work/noref/_site"
if [ "$code" != 1 ]; then
  fail "an anchor without download is refused" "exit $code, expected 1"
elif ! grep -qF 'no anchor carrying download' "$work/out"; then
  fail "an anchor without download is refused" "the anchor is not named"
fi

# A single-quoted value is valid HTML. The gate read double quotes only, so it
# saw neither the anchor nor its `download`: the checkout was refused for the
# wrong reason ("no page links") when the attribute was missing, and a
# single-quoted anchor that had lost it was invisible entirely.
single_quote() { # FILE [strip-download]
  python3 - "$1" "${2:-}" <<'PY'
import sys

path, strip = sys.argv[1], sys.argv[2] == "strip"
with open(path, encoding="utf-8") as fh:
    body = fh.read()
body = body.replace('href="', "href='").replace('" download>', "' download>")
if strip:
    body = body.replace(" download>", ">")
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body)
PY
}

surface "$work/quoted"
single_quote "$work/quoted/_site/index.html"
run "a single-quoted anchor with download passes" "$work/quoted" "$work/quoted/_site"
if [ "$code" != 0 ]; then
  fail "a single-quoted anchor with download passes" "exit $code, expected 0"
fi

surface "$work/quoted-nodl"
single_quote "$work/quoted-nodl/_site/index.html" strip
run "a single-quoted anchor without download is refused" "$work/quoted-nodl" "$work/quoted-nodl/_site"
if [ "$code" != 1 ]; then
  fail "a single-quoted anchor without download is refused" "exit $code, expected 1"
elif ! grep -qF 'no anchor carrying download' "$work/out"; then
  fail "a single-quoted anchor without download is refused" "the anchor is not named"
fi

# `download` is an attribute name, not a word in a tag. A title that says
# "Download the CV" satisfied the grep, so an anchor that navigates instead of
# downloading passed the one leg that exists to catch it.
surface "$work/title"
python3 - "$work/title/_site/index.html" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(' download>', ' title="Download the CV">'))
PY
run "a title that mentions download is refused" "$work/title" "$work/title/_site"
if [ "$code" != 1 ]; then
  fail "a title that mentions download is refused" "exit $code, expected 1"
elif ! grep -qF 'no anchor carrying download' "$work/out"; then
  fail "a title that mentions download is refused" "the anchor is not named"
fi

# A quoted value may hold `>`, and the tag reader stopped at the first one: the
# rest of the tag, including a real `download`, was never read, so a correct
# anchor was refused for the wrong reason.
surface "$work/angle"
python3 - "$work/angle/_site/index.html" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    body = fh.read()
with open(path, "w", encoding="utf-8") as fh:
    fh.write(body.replace(' download>', ' title="CV > more" download>'))
PY
run "a download attribute past a > in a value passes" "$work/angle" "$work/angle/_site"
if [ "$code" != 0 ]; then
  fail "a download attribute past a > in a value passes" "exit $code, expected 0"
fi

run "no checkout is cannot-tell" "$work/no-such-checkout" ""
if [ "$code" != 2 ]; then
  fail "no checkout is cannot-tell" "exit $code, expected 2"
elif ! grep -qF 'missing' "$work/err"; then
  fail "no checkout is cannot-tell" "stderr: $(head -c 200 "$work/err")"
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
  echo "cv-blog: fixture failed" >&2
  exit 1
fi
printf 'ok   cv-blog: %d cases\n' "${#EXPECTED[@]}"
