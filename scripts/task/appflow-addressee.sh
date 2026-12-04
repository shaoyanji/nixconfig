#!/usr/bin/env bash
# appflow-addressee.sh — the letter must not name another employer.
#
#   appflow-addressee.sh <id> <textfile>
#
# Exits 1 and names the offender when any tracked company's core name other
# than the row's own appears in an addressee context — salutation, team
# address, possessive, at/join — never for a bare mention, which is how a
# letter discusses a tool that shares its maker's name. Negative by design: the German
# corpus opens "Sehr geehrte Damen und Herren" and never names the employer,
# so a positive match cannot work — but copy-paste reuse always names the
# wrong one (measured 2026-12-04: the Eficode packet carried the Baseten
# letter through build, gate and review unread). The text source is the
# caller's choice: the gate scans the letter json, the send scans the PDF
# body it is about to transmit.
set -euo pipefail

api=${APPFLOW_API:-https://delphi.cloudforest-kardashev.ts.net:8450}
id=${1:?usage: appflow-addressee.sh <id> <textfile>}
textfile=${2:?usage: appflow-addressee.sh <id> <textfile>}
[ -s "$textfile" ] || {
  echo "appflow-addressee: $textfile is empty or missing" >&2
  exit 2
}

enc() { jq -rn --arg v "$1" '$v | @uri'; }
get() {
  curl -sS --max-time 30 "$api$1" || {
    echo "appflow-addressee: no answer from $api$1" >&2
    exit 2
  }
}

row=$(get "/api/application-get?id=$(enc "$id")")
own=$(jq -r '.[0].company // empty' <<<"$row")
[ -n "$own" ] || {
  echo "appflow-addressee: no application $id in the archive" >&2
  exit 2
}

suffixes='s/ *\(GmbH\|AG\|SE\|KGaA\|KG\|UG\|gGmbH\|mbH\|Inc\.\?\|Ltd\.\?\|LLC\|plc\|SA\|SAS\|s\.r\.o\.\|oHG\|e\.V\.\|& Co\. KG\)\b.*//'
own_core=$(printf '%s' "$own" | sed "s/ *([^)]*)//g; $suffixes")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
get /api/applications-export |
  jq -r '.[].company // empty' |
  sed "s/ *([^)]*)//g; $suffixes" |
  awk 'length($0) >= 4' | sort -u >"$work/companies"

# Conviction belongs to addressee contexts, not bare tokens. Measured across
# the letter corpus 2026-12-04: a letter names its employer exactly once, in
# the salutation — so copy-paste reuse always carries "Dear <wrong> team",
# while a bare-token rule convicts honest technology discussion ("GitLab CI"
# on the 0G letter, with gitlab a live tracked employer). The fence is the
# context, never the company: a tool-named employer in an addressee position
# convicts exactly like any other. Accepted residual, a judgment call: a
# foreign employer named only in unmarked prose ("I admire X.") slips through
# — wholesale reuse, the incident class, never reads that way.
fail=0
while IFS= read -r other; do
  [ -n "$other" ] || continue
  [ "$other" = "$own_core" ] && continue
  esc=$(printf '%s' "$other" | sed 's/[][\.^$*+?{}|()]/\\&/g')
  if grep -qE "(^|[^A-Za-z0-9])((Dear|dear) $esc([^A-Za-z0-9]|$)|$esc team([^A-Za-z0-9]|$)|$esc['’]s([^A-Za-z0-9]|$)|[Aa]t $esc([^A-Za-z0-9]|$)|[Jj]oin(ing)? $esc([^A-Za-z0-9]|$))" "$textfile"; then
    echo "appflow-addressee: FAIL the letter for $id names $other — written for another employer" >&2
    fail=1
  fi
done <"$work/companies"
exit "$fail"
