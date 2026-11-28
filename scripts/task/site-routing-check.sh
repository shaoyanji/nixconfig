#!/usr/bin/env bash
# site-routing-check.sh — every page in a build offers the CV its record names.
#
# `site-routing.sh` is the routing judge: it reads the finished HTML against the
# records that name each page's CV, so a template that keeps a stale href fails
# there instead of shipping the wrong PDF. It ran only inside the `matt-site`
# derivation, which left one hole: a build already in the store — the thing a
# deploy would publish — had no standalone answer, and a copy of one had none at
# all. The link and copies gates cannot see this either: `href="../cv-energy.pdf"`
# on the fleet page resolves, downloads, and is the wrong document.
#
# So this resolves the build the way `checks:site:copies` does — by
# `.#ATTR.outPath`, never by building — and judges it with this tree's records.
# An unbuilt attr is a cannot-tell, not a divergence: a gate spends no build
# budget, and `task matt:build` is the fix it prints.
#
# Usage: site-routing-check.sh
#   DIR=      judge that directory instead of this tree's build
#   RECORDS=  the record directory (default lib/matt)
#   ATTR=     which site attr (default sites.matt-site)
#   JUDGE=    the judge to run (default scripts/task/site-routing.sh)
#
# EXIT
#   0 every page agrees with its record
#   1 a page does not
#   2 cannot tell: the attr does not evaluate, the build is not here, a record
#     file is missing, or the judge reported bad input
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

ATTR=${ATTR:-sites.matt-site}
DIR=${DIR:-}
RECORDS=${RECORDS:-lib/matt}
JUDGE=${JUDGE:-scripts/task/site-routing.sh}
EVAL_TIMEOUT=${EVAL_TIMEOUT:-120}

records=(
  "$RECORDS/cases.json"
  "$RECORDS/cases.de.json"
  "$RECORDS/briefs.json"
  "$RECORDS/briefs.de.json"
)

missing=()
for record in "${records[@]}"; do
  [ -f "$record" ] || missing+=("$record")
done
if [ "${#missing[@]}" -ne 0 ]; then
  echo "site-routing-check: no record at ${missing[*]} — cannot tell" >&2
  exit 2
fi

if [ -n "$DIR" ]; then
  out=$(readlink -f "$DIR" 2>/dev/null)
  if [ -z "$out" ] || [ ! -d "$out" ]; then
    echo "site-routing-check: $DIR is not a directory — cannot tell" >&2
    exit 2
  fi
else
  # Either spelling is a ref: `.sites.matt-site` or `sites.matt-site`.
  case $ATTR in
    .*) ref=$ATTR ;;
    *) ref=".#$ATTR" ;;
  esac
  out=$(timeout "$EVAL_TIMEOUT" nix eval --raw "${ref}.outPath" 2>/dev/null)
  if [ -z "$out" ]; then
    echo "site-routing-check: ${ref}.outPath does not evaluate here — cannot tell" >&2
    exit 2
  fi
  if [ ! -d "$out" ]; then
    echo "site-routing-check: $out is not built here — a gate spends no build budget" >&2
    echo "     fix: task matt:build" >&2
    exit 2
  fi
fi

bash "$JUDGE" "$out" "${records[@]}"
rc=$?
case $rc in
  0) exit 0 ;;
  1) exit 1 ;;
  *)
    echo "site-routing-check: the judge could not read its input (exit $rc) — cannot tell" >&2
    exit 2
    ;;
esac
