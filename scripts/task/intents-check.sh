#!/usr/bin/env bash
# intents-check.sh — the intent/capability schema gate (flake/intents.nix).
# Evaluates .#intents.gateReport: every declared kind's gate resolves to a real
# task, every capability provides declared kinds and a declared evidence floor,
# the admit() samples land their intended verdicts, and every xs source in the
# committed snapshot has a capability declaration. ACTION-verb coverage is
# reported, not gated — the field is free prose. ~3 s, eval only.
#
# With one argument, judges that file's JSON instead of evaluating — the
# fixture's seeded reports. Judgment is identical either way: ok means
# failures == [].
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [ $# -ge 1 ]; then
  report="$(cat "$1")"
else
  # A pure eval cannot see `builtins.currentSystem`, so flake/outputs.nix takes
  # the x86_64 work system for task-list.json, and an aarch64 host with no
  # builder has nothing to build it with. Same fallback as lib/kg-graph.sh.
  err=$(mktemp)
  if ! report="$(nix eval --json .#intents.gateReport 2>"$err")"; then
    if ! report="$(nix eval --impure --json .#intents.gateReport 2>"$err")" &&
      grep -q 'task-list.json.drv\|local builds are disabled' "$err"; then
      echo "intents: materialising the bounded task-list witness, then retrying the eval" >&2
      bash scripts/task/checks-compile.sh task-list >/dev/null
      report="$(nix eval --impure --json .#intents.gateReport 2>"$err")"
    fi
  fi
  rm -f "$err"
fi

ok="$(jq -r '.ok' <<<"$report")"
failures="$(jq -r '.failures | length' <<<"$report")"
verbs="$(jq -r '.undeclaredVerbs | length' <<<"$report")"
actors="$(jq -r '(.verbActorArtifacts // []) | length' <<<"$report")"
kindverbs="$(jq -r '(.verbKindArtifacts // []) | length' <<<"$report")"
sources="$(jq -r '.undeclaredSources | length' <<<"$report")"
# The ceiling lives with the census (flake/intents.nix, xs-action-verb-ceiling);
# this branch only names it, so there is one number to lower, never two.
ceiling="$(jq -r '.verbCeiling // "?"' <<<"$report")"

if [ "$ok" = "true" ] && [ "$failures" = "0" ] && [ "$sources" = "0" ]; then
  echo "intents ok: ${failures} failures — kinds' gates resolve, capabilities declared, admit verdicts as intended, all xs sources declared (${verbs} ACTION prefixes outside the verb table after alias/actor/kind normalization: ${actors} actor tags, ${kindverbs} kind-prefixed dispatches; ceiling ${ceiling}, never raised)"
else
  echo "intents FAIL (${failures} failure(s), ${sources} undeclared source(s), ok=${ok}):" >&2
  if [ "$failures" != "0" ]; then
    jq -r '.failures[] | "  - \(.)"' <<<"$report" >&2
  else
    echo "  - report inconsistent: ok=${ok} with no failure rows" >&2
  fi
  if [ "$sources" != "0" ]; then
    jq -r '.undeclaredSources[] | "  - undeclared source: \(.)"' <<<"$report" >&2
  fi
  exit 1
fi
