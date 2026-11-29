#!/usr/bin/env bash
# Regression fixture for checks:cv:evidence
# (scripts/task/cv-evidence-check.sh — a skills line is a claim, and a claim
# needs a source).
#
# The drift this catches is the one the gate was written after: measured
# 2026-11-27, `lib/matt/resume.cv.json` carried a DevOps keyword at "Master" that
# nothing rendered, so the public line claimed a technology for months with no
# artifact and no reader. The gate reads real corpora and real PDF text, so the
# fixture asks it of a copy of the corpora (`ROOT=`) and of the tree's own built
# site (`ARTIFACT=`), and seeds the two shapes:
#
#   render   a stack item no built CV prints — the claim a template drops.
#   align    a DevOps keyword in a JSON Resume that the rendered stack lacks.
#
# Both are the same failure the audit reported, and both are silent in every
# other gate: they are text in a corpus, not bytes on a host.
#
# No build budget and no network: the artifact is the build this tree already
# has, and the corpora are copied JSON. Exit 0 every case behaves, 2 the fixture
# cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/cv-evidence-check.sh"

[ -f "$gate" ] || {
  echo "fixture: $gate missing" >&2
  exit 2
}
for tool in python3 jq pdftotext; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "fixture: $tool missing" >&2
    exit 2
  }
done

artifact="${ARTIFACT_SRC:-}"
if [ -z "$artifact" ]; then
  command -v nix >/dev/null 2>&1 && artifact=$(nix eval --raw "$repo#sites.matt-site.outPath" 2>/dev/null)
fi
[ -n "$artifact" ] || artifact=/tmp/matt-site
[ -d "$artifact" ] || {
  echo "fixture: no built site at $artifact — run task matt:build first" >&2
  exit 2
}
compgen -G "$artifact/*.pdf" >/dev/null || {
  echo "fixture: $artifact holds no PDF" >&2
  exit 2
}

expected="a clean corpus passes
a stack item no CV prints fails by name
a DevOps keyword the stack lacks fails by name
no artifact cannot tell"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A copy of the corpus, not a synthetic one: the gate's job is to agree with the
# PDFs the template actually produced, and a made-up stack would prove nothing.
# Everything else is linked, because the provider probes read files by path from
# the root (a probe against a real artifact has to resolve from here too).
root="$tmp/root"
mkdir -p "$root/lib"
for entry in "$repo"/*; do
  name=$(basename "$entry")
  [ "$name" = lib ] && continue
  ln -s "$entry" "$root/$name"
done
for entry in "$repo"/lib/*; do
  name=$(basename "$entry")
  [ "$name" = matt ] && continue
  ln -s "$entry" "$root/lib/$name"
done
cp -R "$repo/lib/matt" "$root/lib/matt"

empty_packets="$tmp/packets"
mkdir -p "$empty_packets"

fail=0
cases=0
ran=()
run() { # name want_rc needle root artifact
  local name="$1" want="$2" needle="$3" use_root="$4" use_artifact="$5" out rc
  cases=$((cases + 1))
  ran+=("$name")
  out="$(ROOT="$use_root" ARTIFACT="$use_artifact" PACKETS="$empty_packets" \
    bash "$gate" 2>&1)"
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

run "a clean corpus passes" 0 "stack item(s) render" "$root" "$artifact"

# render — the claim a template drops. A technology in the stack that appears in
# no built PDF is exactly what a reader cannot check.
jq '.stack[0].items += ["Quantum Cobol"]' "$root/lib/matt/profile.json" >"$tmp/p.json" &&
  mv "$tmp/p.json" "$root/lib/matt/profile.json"
run "a stack item no CV prints fails by name" 1 \
  'Quantum Cobol" is in the stack but no built CV prints it' "$root" "$artifact"

cp "$repo/lib/matt/profile.json" "$root/lib/matt/profile.json"

# align — the DevOps line in a JSON Resume that renders nothing may not outrun
# the stack the PDFs print.
jq '(.skills[] | select((.name | ascii_downcase) | contains("devops")) | .keywords) += ["Hyperledger"]' \
  "$root/lib/matt/resume.cv.json" >"$tmp/r.json" &&
  mv "$tmp/r.json" "$root/lib/matt/resume.cv.json"
run "a DevOps keyword the stack lacks fails by name" 1 \
  'DevOps keyword "Hyperledger" is not in the rendered stack' "$root" "$artifact"

cp "$repo/lib/matt/resume.cv.json" "$root/lib/matt/resume.cv.json"

run "no artifact cannot tell" 2 "no artifact at" "$root" "$tmp/absent"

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

echo "cv-evidence fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
