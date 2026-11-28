#!/usr/bin/env bash
# cv-working-copy-check.sh — a packet must not be built from prose the corpus dropped.
#
# A packet build reads $APPFLOW_CONFIG/{resume,lebenslauf}.json — working copies a
# person edits — while the site builds lib/matt/{resume,lebenslauf}.json from the rows.
# They are the same document in two places, and nothing compared them: on 2026-11-28 a
# 07:52 packet carried a CV projected from a copy older than the prose review, so only
# its letter could ship, and the mismatch was found by reading both by hand.
#
# The PII block is the copy's own — email, image, location, profiles, signature, phone
# and url are merged in by `apps:pii:sync` — so it is subtracted before the comparison.
# What remains is corpus-owned prose, and any disagreement there is the drift: a packet
# whose CV says something the published CV does not.
#
# Usage: cv-working-copy-check.sh
#   CONFIG=<dir>   working copies (default $APPFLOW_CONFIG, else ~/.config/appflow)
#   CORPUS=<dir>   the tree's corpora (default lib/matt)
#
# EXIT
#   0  every copy present says what the corpus says; copies absent from this host are
#      skipped by name, because CI has none and an absent copy cannot send anything
#   1  a copy disagrees, with the differing lines named (never the PII block)
#   2  cannot tell: no jq, or a corpus file the tree should carry is missing
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

config=${CONFIG:-${APPFLOW_CONFIG:-$HOME/.config/appflow}}
corpusdir=${CORPUS:-lib/matt}
pii='del(.basics.email, .basics.image, .basics.location, .basics.profiles, .basics.signature, .basics.phone, .basics.url)'

command -v jq >/dev/null 2>&1 || {
  echo "cv-working-copy: jq missing" >&2
  exit 2
}

comparable=0
drifted=0
for file in resume.json lebenslauf.json; do
  corpus="$corpusdir/$file"
  if [ ! -r "$corpus" ]; then
    echo "cv-working-copy: no corpus at $corpus" >&2
    exit 2
  fi
  copy="$config/$file"
  if [ ! -r "$copy" ]; then
    echo "skip $file: no working copy in $config"
    continue
  fi
  comparable=$((comparable + 1))
  left=$(mktemp)
  right=$(mktemp)
  if ! jq -S "$pii" "$copy" >"$left" 2>/dev/null || ! jq -S "$pii" "$corpus" >"$right" 2>/dev/null; then
    rm -f "$left" "$right"
    echo "cv-working-copy: $file is not readable JSON on one side" >&2
    exit 2
  fi
  if diff -q "$left" "$right" >/dev/null; then
    echo "ok   $file says what $corpus says"
  else
    drifted=1
    echo "FAIL $file disagrees with $corpus — a packet built from this copy carries a CV the site does not publish:" >&2
    diff -u "$left" "$right" | grep -E '^[+-][[:space:]]+"' | head -6 >&2
  fi
  rm -f "$left" "$right"
done

if [ "$comparable" = 0 ]; then
  echo "skip compare: no working copies on this host — nothing a packet could read"
  exit 0
fi

[ "$drifted" = 0 ] || exit 1
echo "ok   cv-working-copy: $comparable working copy/copies match the corpus"
