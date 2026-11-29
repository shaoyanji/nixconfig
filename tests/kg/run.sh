#!/usr/bin/env bash
# Regression fixture for `task checks:kg` (scripts/task/kg-check.sh).
#
# kg-check.sh reads the compiled graph through the shared resolver, and
# KG_GRAPH=<file> makes it skip nix and judge a mutated copy — the drift path
# the gate itself provides. Each mutation is a real drift class the gate
# exists to refuse: a one-sided rename leaves an edge pointing at no node, a
# projection that stopped reading files returns a nearly-empty graph, an
# inverted serves edge still resolves while pointing intent -> capability,
# a broken query surface cannot hide an object-shaped wrong type, a missing
# reverse mention, malformed task rows, or the two blast input-contract
# failures (a bare target answering empty and an unknown target dying as 141),
# and a stats field that stopped counting prints a number the layer it
# describes contradicts.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Resolve the real compiled graph once through the gate's own resolver.
. "$repo/scripts/task/lib/kg-graph.sh"
G="$(kg_graph_path)" || { echo "fixture: graph resolve failed" >&2; exit 2; }
[ -s "$G" ] || { echo "fixture: no graph at $G" >&2; exit 2; }

fail=0

# 1. A one-sided rename — an edge endpoint no node carries.
jq '(.edges[0].to) = "ghost:renamed-away"' "$G" >"$tmp/renamed.json"
out=$(KG_GRAPH="$tmp/renamed.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'edge endpoints resolve' <<<"$out" ; then
  echo "ok   dangling endpoint refused, check named"
else
  echo "FAIL dangling endpoint: rc=$rc"; echo "$out" | tail -6; fail=1
fi

# 2. A projection that silently stopped reading files — the floor fires.
jq '.nodes = [] | .edges = []' "$G" >"$tmp/empty.json"
out=$(KG_GRAPH="$tmp/empty.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'non-trivial' <<<"$out" ; then
  echo "ok   empty projection refused, floor named"
else
  echo "FAIL empty projection: rc=$rc"; echo "$out" | tail -6; fail=1
fi

# 3. An inverted serves edge — both endpoints still resolve, so only the
# layer's directed shape can refuse it.
jq '(.edges | map(.type) | index("serves")) as $i
    | if $i == null then error("no serves edge") else
        .edges[$i] as $e
        | .edges[$i].from = $e.to
        | .edges[$i].to = $e.from
      end' "$G" >"$tmp/serves-inverted.json" || {
  echo "fixture: graph carries no serves edge" >&2
  exit 2
}
out=$(KG_GRAPH="$tmp/serves-inverted.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'serves: capability -> intent' <<<"$out"; then
  echo "ok   inverted serves edge refused, shape named"
else
  echo "FAIL inverted serves edge: rc=$rc"; echo "$out" | tail -6; fail=1
fi

# 4. An object-shaped result is not invisible to the type check. kg-query's
# comention rows are objects, so the gate reads `.id` there as well as plain
# strings; a wrong object prefix must still fail.
cat >"$tmp/wrong-type-query.sh" <<EOF
#!/usr/bin/env bash
if [ "\$1" = host ]; then
  out="\$(bash "$repo/scripts/task/kg-query.sh" "\$@" 2>/dev/null)"; qrc=\$?
  if [ \$qrc -ne 0 ]; then
    printf '%s\n' "\$out"
    exit \$qrc
  fi
  jq -c '.results = [{id: "task:not-a-host"}] | .count = 1' <<<"\$out"
else
  exec bash "$repo/scripts/task/kg-query.sh" "\$@"
fi
EOF
out=$(KG_GRAPH="$G" KG_QUERY="$tmp/wrong-type-query.sh" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'host result types' <<<"$out"; then
  echo "ok   object result type refused, check named"
else
  echo "FAIL object result type: rc=$rc"; echo "$out" | tail -8; fail=1
fi

# 5. The doc reverse walk reads the answer rows themselves. Dropping the
# reverse mention from host answers must be named; reading `.id` on the doc
# pattern's string rows used to skip the walk and call that green.
cat >"$tmp/broken-reverse-query.sh" <<EOF
#!/usr/bin/env bash
if [ "\$1" = host ]; then
  out="\$(bash "$repo/scripts/task/kg-query.sh" "\$@" 2>/dev/null)"; qrc=\$?
  if [ \$qrc -ne 0 ]; then
    printf '%s\n' "\$out"
    exit \$qrc
  fi
  jq -c '.results |= map(select(. != "doc:AGENTS.md")) | .count = (.results | length)' <<<"\$out"
else
  exec bash "$repo/scripts/task/kg-query.sh" "\$@"
fi
EOF
out=$(KG_GRAPH="$G" KG_QUERY="$tmp/broken-reverse-query.sh" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'reverse: doc AGENTS.md ->' <<<"$out"; then
  echo "ok   missing reverse mention refused, row named"
else
  echo "FAIL missing reverse mention: rc=$rc"; echo "$out" | tail -8; fail=1
fi

# 6. A stats field that stopped counting. The block is quoted without a query —
# the published sites and `ops:kg` print these numbers — so a field that
# disagrees with the nodes it counts is the same silent drift as an empty
# projection, one field at a time. `notes` was the field nothing reconciled.
jq '.stats.notes = 0' "$G" >"$tmp/stats-collapsed.json"
out=$(KG_GRAPH="$tmp/stats-collapsed.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'stats: notes says 0' <<<"$out"; then
  echo "ok   collapsed stats field refused, field named"
else
  echo "FAIL collapsed stats field: rc=$rc"; echo "$out" | tail -6; fail=1
fi

# 7. The task and blast surfaces answer in shapes rows() cannot see. One broken
# query surface carries all four regressions, so one gate invocation must name
# each failure: a task row that is not a route row, a positive blast envelope
# whose count disagrees with its entities, a bare blast target accepted as an
# empty answer, and the unknown-target suggestion path dying as 141.
cat >"$tmp/broken-task-blast-query.sh" <<EOF
#!/usr/bin/env bash
if [ "\$1" = task ]; then
  out="\$(bash "$repo/scripts/task/kg-query.sh" "\$@" 2>/dev/null)"; qrc=\$?
  if [ \$qrc -ne 0 ]; then
    printf '%s\n' "\$out"
    exit \$qrc
  fi
  jq -c '.results = ["task:not-a-route-row"] | .count = 1' <<<"\$out"
elif [ "\$1" = blast ]; then
  case "\$2" in
    host:kg-check-no-such-node)
      exit 141
      ;;
    *:*)
      out="\$(bash "$repo/scripts/task/kg-query.sh" "\$@" 2>/dev/null)"; qrc=\$?
      if [ \$qrc -ne 0 ]; then
        printf '%s\n' "\$out"
        exit \$qrc
      fi
      jq -c '.impacted_count = 0' <<<"\$out"
      ;;
    *)
      printf '%s\n' '{"target":"","impacted_count":0,"impacted_entities":[],"backend":"jq"}'
      ;;
  esac
else
  exec bash "$repo/scripts/task/kg-query.sh" "\$@"
fi
EOF
out=$(KG_GRAPH="$G" KG_QUERY="$tmp/broken-task-blast-query.sh" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
missing=""
for needle in \
  'task result rows' \
  'blast result shape' \
  'bare blast target did not fail' \
  'blast typo exits 141 (expected 2)'; do
  grep -qF -- "$needle" <<<"$out" || missing="${missing}${missing:+, }${needle}"
done
if [ $rc -eq 1 ] && [ -z "$missing" ]; then
  echo "ok   task/blast surface regressions refused, checks named"
else
  echo "FAIL task/blast surface: rc=$rc missing=${missing:-none}"; echo "$out" | tail -12; fail=1
fi

# 8. The real graph passes.
if KG_GRAPH="$G" bash "$repo/scripts/task/kg-check.sh" >/dev/null 2>&1; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live graph"; fail=1
fi

[ $fail -eq 0 ] && echo "kg:test: all cases pass"
exit $fail
