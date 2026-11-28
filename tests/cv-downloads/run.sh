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
# compares hashes, and the record read-back that needs a tagged PDF is a different
# gate. The cases are the four answers the leg has — six matching PDFs pass, one
# changed byte fails by name, a PDF the build carries that the host does not serve
# fails, and a build with no PDFs at all is a cannot-tell rather than a pass.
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
run() { # name want_rc needle
  local name="$1" want="$2" needle="$3" out rc
  cases=$((cases + 1))
  ran+=("$name")
  out="$(BUILD="$build" URL="$base" bash "$gate" --bytes 2>&1)"
  rc=$?
  if [ "$rc" != "$want" ]; then
    echo "FAIL ${name}: exit ${rc}, want ${want}"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$out"; then
    echo "FAIL ${name}: output lacks '${needle}'"
    printf '%s\n' "$out" | sed 's/^/     /'
    fail=1
    return
  fi
  echo "ok   ${name} (exit ${rc})"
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
elif ! grep -qF -- 'cv-extra.pdf is published by this build and has no record' <<<"$out"; then
  echo "FAIL ${name}: the unrecorded CV is not named"
  printf '%s\n' "$out" | sed 's/^/     /'
  fail=1
else
  echo "ok   ${name} (exit ${rc})"
fi
rm -f "$build/cv-extra.pdf" "$served/cv-extra.pdf"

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
  printf '%s\n' "${ran[@]}" | grep -qxF -- "$name" || {
    echo "FAIL case never ran: ${name}"
    fail=1
  }
done <<<"$expected"

echo "cv-downloads fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
