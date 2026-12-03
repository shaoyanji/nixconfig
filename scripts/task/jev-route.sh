#!/usr/bin/env bash
# jev-route — one classify call per turn; the label IS the route token.
#
# stdin:  the task sentence (one call per turn — this is the only model spend
#         the steward loop makes).
# stdout: `label|probability|margin` (e.g. `flake-change|0.89|0.21`). On a
#         needs_review the row still prints — the top choice is the record.
# Exit:   0 selected · 2 needs_review · 1 error (engine down, bad JSON).
#
# The label it returns is what xs-micro-turn posts as the subject's route and
# what pane-nudge puts in the nudge line, so one classification carries the
# whole turn instead of a prose brief per pane.
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CRITERIA=${CRITERIA:-$ROOT/.agents/skills/router/assets/labels.json}
MIN_P=${MIN_P:-0.8}
MIN_M=${MIN_M:-0.15}

die() { printf 'jev-route: %s\n' "$*" >&2; exit 1; }
[ -r "$CRITERIA" ] || die "no criteria file at $CRITERIA"
[ -t 0 ] && die "task sentence expected on stdin"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

sentence=$(cat)

if command -v jev-decide >/dev/null; then
  if out=$(printf '%s' "$sentence" | jev-decide classify --provider typesafe --text-file - \
    --criteria "$CRITERIA" --min-probability "$MIN_P" --min-margin "$MIN_M" 2>/dev/null); then
    rc=0
  else
    rc=$?
  fi
  [ "$rc" -le 2 ] || die "jev-decide exited $rc"
  printf '%s' "$out" >"$tmp"

  row=$(jq -r '.decisions.category // empty
    | [.value, (.probability // 0 | tostring), (.margin // 0 | tostring)] | join("|")' "$tmp")
  [ -n "$row" ] || die "no decision row in the response"
  printf '%s\n' "$row"

  status=$(jq -r '.decisions.category.status // "selected"' "$tmp")
  [ "$status" = "needs_review" ] && exit 2
  exit 0
fi

# Hosted-TypeSafe HTTP fallback: delphi carries no jev-decide binary, and the
# hosted API answers the same classification. Shape notes are load-bearing:
# criteria is a label -> description OBJECT (an array is a 422), the question
# object is flat, and the model field is mandatory — jevdecide skill, measured.
[ -n "${TYPESAFE_API_KEY:-}" ] || {
  [ -r "$HOME/.hermes/.env" ] || die "jev-decide missing and no ~/.hermes/.env for TYPESAFE_API_KEY"
  set -a; . "$HOME/.hermes/.env"; set +a
}
[ -n "${TYPESAFE_API_KEY:-}" ] || die "jev-decide missing and TYPESAFE_API_KEY unset"

body=$(jq -n --arg s "$sentence" --argjson c "$(cat "$CRITERIA")" \
  --arg ins "Pick the one label that best names this task's shape." \
  '{model:"jev-latest", state:$s,
    questions:{category:{type:"choice",
      instructions:$ins,
      criteria:$c}}}')

printf '%s' "$body" | curl -fsS --max-time 25 -H 'content-type: application/json' \
  -H "authorization: Bearer $TYPESAFE_API_KEY" --data @- \
  https://api.typesafe.ai/v1/systemone >"$tmp" 2>/dev/null || die "typesafe transport failure"

row=$(jq -r '.answers.category // empty
  | .choice as $c
  | (.probabilities | to_entries | sort_by(-.value)) as $p
  | [$c, ($p[0].value // 0 | tostring), ((($p[0].value // 0) - ($p[1].value // 0)) * 1000000 | round / 1000000 | tostring)]
    | join("|")' "$tmp" 2>/dev/null) || die "malformed typesafe response"
[ -n "$row" ] || die "no answer row in the typesafe response"

p=$(printf '%s' "$row" | cut -d'|' -f2)
m=$(printf '%s' "$row" | cut -d'|' -f3)
printf '%s\n' "$row"

awk -v p="$p" -v m="$m" -v mp="$MIN_P" -v mm="$MIN_M" \
  'BEGIN{exit !(p+0 >= mp+0 && m+0 >= mm+0)}' && exit 0
exit 2
