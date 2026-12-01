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
# failures (a bare target answering empty and an unknown target dying as 141), a
# stats field that stopped counting prints a number the layer it describes
# contradicts, a citation marker rewrite leaves every page in place while the
# layer behind it nearly empties, and the two parsed layers — doc links and module
# imports — collapse to one edge when their parser stops matching. The last drift
# replays the 2026-11 orphan merge: the taskfiles and graph agree because both lost
# the same gates, while the independent check inventory still names their rows.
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

# Resolve the inventory once as well. Exporting the gate's fixture seam keeps
# every mutation below on the same independent witness and avoids paying one
# flake eval per case; the orphan-merge case overrides it with the parent TSV.
if ! (cd "$repo" && nix eval --raw .#checkInventory.tsv) >"$tmp/live-check-inventory.tsv" 2>/dev/null; then
  echo "fixture: check-inventory resolve failed" >&2
  exit 2
fi
export KG_CHECK_INVENTORY="$tmp/live-check-inventory.tsv"
if ! task --dir "$repo" --list-all --json >"$tmp/live-tasks.json" 2>/dev/null; then
  echo "fixture: task-surface resolve failed" >&2
  exit 2
fi
export KG_TASKS_JSON="$tmp/live-tasks.json"

fail=0

case_keys=()
case_pids=()

(
# 1. A one-sided rename — an edge endpoint no node carries.
jq '(.edges[0].to) = "ghost:renamed-away"' "$G" >"$tmp/renamed.json"
out=$(KG_GRAPH="$tmp/renamed.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'edge endpoints resolve' <<<"$out" ; then
  echo "ok   dangling endpoint refused, check named"
else
  echo "FAIL dangling endpoint: rc=$rc"; echo "$out" | tail -6; fail=1
fi
  exit $fail
) >"$tmp/case-01.out" 2>&1 &
case_keys+=("01")
case_pids+=("$!")

(
# 2. A projection that silently stopped reading files — the floor fires.
jq '.nodes = [] | .edges = []' "$G" >"$tmp/empty.json"
out=$(KG_GRAPH="$tmp/empty.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] && grep -q 'non-trivial' <<<"$out" ; then
  echo "ok   empty projection refused, floor named"
else
  echo "FAIL empty projection: rc=$rc"; echo "$out" | tail -6; fail=1
fi
  exit $fail
) >"$tmp/case-02.out" 2>&1 &
case_keys+=("02")
case_pids+=("$!")

(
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
  exit $fail
) >"$tmp/case-03.out" 2>&1 &
case_keys+=("03")
case_pids+=("$!")

(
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
  exit $fail
) >"$tmp/case-04.out" 2>&1 &
case_keys+=("04")
case_pids+=("$!")

(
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
  exit $fail
) >"$tmp/case-05.out" 2>&1 &
case_keys+=("05")
case_pids+=("$!")

(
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
  exit $fail
) >"$tmp/case-06.out" 2>&1 &
case_keys+=("06")
case_pids+=("$!")

(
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
  exit $fail
) >"$tmp/case-07.out" 2>&1 &
case_keys+=("07")
case_pids+=("$!")

(
# 8. The orphan-merge regression behind 62da7c29: the parent tree still had
# inventory rows for gates whose task definitions the merge dropped. The graph
# and go-task agreed there because both read the same broken task surface, so
# only the independent inventory can refuse it. Replay the shape, not the
# commit: seven canonical tasks the live inventory names are removed from both
# the graph and go-task's answer while the inventory keeps their rows. No clone
# is asked for that sha — it is absent from a fresh one and from any shallow CI
# checkout, which is how this case first landed red here.
dropped=(checks:repo:agents-ceiling checks:repo:agents-ceiling:test
  checks:repo:blobs checks:repo:hostpaths checks:repo:hostpaths:test
  checks:repo:paths checks:repo:paths:test)
printf '%s\n' "${dropped[@]}" >"$tmp/dropped-tasks.txt"
# No pipe into grep -q here: grep exits on the first match, the writer dies
# SIGPIPE, and pipefail reads the pipeline as a failed lookup — a race that
# reported live rows as missing, naming whichever row the scheduling loss hit
# (measured 2026-11-29: agents-ceiling in one run, blobs in the next).
cut -f2 "$KG_CHECK_INVENTORY" >"$tmp/inventory-names"
for name in "${dropped[@]}"; do
  if ! grep -qx "$name" "$tmp/inventory-names"; then
    echo "fixture: $name is not a live inventory row" >&2
    exit 2
  fi
done
cp "$tmp/live-tasks.json" "$tmp/orphan-live-tasks.json"
drop_json="$(jq -R . "$tmp/dropped-tasks.txt" | jq -s 'map(select(length > 0))')"
if ! jq --argjson drop "$drop_json" '
  ($drop | map("task:" + .)) as $dropids
  | .nodes |= map(select(.id as $id | ($dropids | index($id)) == null))
  | .edges |= map(select(.from as $f | .to as $t
      | (($dropids | index($f)) == null and ($dropids | index($t)) == null)))
  | .stats.tasks = ([.nodes[] | select(.type == "task")] | length)
  | .stats.edges = (.edges | length)
  | .stats.recordedEdges = ([.edges[] | select(has("evidence"))] | length)
' "$G" >"$tmp/orphan-merge-graph.json" ||
  ! jq --argjson drop "$drop_json" \
    '.tasks |= map(select(.name as $n | ($drop | index($n)) == null))' \
    "$tmp/orphan-live-tasks.json" >"$tmp/orphan-merge-tasks.json"; then
  echo "fixture: could not build the orphan-merge surface" >&2
  exit 2
fi
out=$(KG_GRAPH="$tmp/orphan-merge-graph.json" \
  KG_TASKS_JSON="$tmp/orphan-merge-tasks.json" \
  bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
missing=""
while read -r gone; do
  grep -qF -- "$gone" <<<"$out" || missing="${missing}${missing:+, }${gone}"
done <"$tmp/dropped-tasks.txt"
if [ $rc -eq 1 ] &&
  grep -q 'check inventory rows disagree with graph checks task nodes' <<<"$out" &&
  ! grep -q 'task nodes disagree with go-task' <<<"$out" &&
  [ -z "$missing" ]; then
  echo "ok   orphan-merge task surface refused, inventory rows named"
else
  echo "FAIL orphan-merge task surface: rc=$rc missing=${missing:-none}"; echo "$out" | tail -14; fail=1
fi
  exit $fail
) >"$tmp/case-08.out" 2>&1 &
case_keys+=("08")
case_pids+=("$!")

(
# 9. The host-map duplicate-machine class. A host node's `lan_ip` is a machine's
# identity on the LAN, so two `host:` nodes answering one address is how
# fcaae9aa registered diogenes: it copied bitlockerpremium's row, and the query
# surface went on answering `ops:kg:host` for one machine with two owners while
# every other check stayed green. Replay the copy on the real graph. Hosts with
# no address (`""`) are not claims, which the HEAD case below proves by passing
# a fleet that is mostly addressless.
jq '(.nodes | map({(.id): .}) | add) as $n
    | ($n["host:diogenes"].lan_ip // "") as $ip
    | if $ip == "" then error("diogenes carries no lan_ip") else
        .nodes |= map(if .id == "host:bitlockerpremium" then .lan_ip = $ip else . end)
      end' "$G" >"$tmp/hostmap-duplicate.json" || {
  echo "fixture: the graph carries no lan_ip to duplicate" >&2
  exit 2
}
# The address to expect is read from the mutated graph, not pinned to the one
# diogenes happens to hold today: a renumbered host is not a regression, and a
# literal here failed this case (missing=192.168.3.29) with the gate correct.
dup_ip="$(jq -r '[.nodes[] | select(.id == "host:bitlockerpremium")] | .[0].lan_ip // ""' \
  "$tmp/hostmap-duplicate.json")"
if [ -z "$dup_ip" ]; then
  echo "fixture: the duplicate carries no address to assert" >&2
  exit 2
fi
out=$(KG_GRAPH="$tmp/hostmap-duplicate.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
missing=""
for needle in "$dup_ip" 'bitlockerpremium' 'diogenes'; do
  grep -qF -- "$needle" <<<"$out" || missing="${missing}${missing:+, }${needle}"
done
if [ $rc -eq 1 ] && [ -z "$missing" ]; then
  echo "ok   duplicate host address refused, both claimants named"
else
  echo "FAIL duplicate host address: rc=$rc missing=${missing:-none}"; echo "$out" | tail -8; fail=1
fi
  exit $fail
) >"$tmp/case-09.out" 2>&1 &
case_keys+=("09")
case_pids+=("$!")

(
# 10. An alias is a second spelling of one task, so it carries that task's own
# description: the gate joins `aliasOf` to the canonical node and compares
# `desc`. The surface checks prove the alias NAME agrees with go-task, and case 8
# keeps the task rows honest; neither looks at the description. Dropping the one
# clause (`… and $n["task:" + .aliasOf].desc == .desc`) left every earlier case
# green (measured 2026-11-30), so an alias could answer for a task described
# differently while the gate went on saying ok. The alias is derived: a rename or
# a new alias is not a regression.
alias_id="$(jq -r '[.nodes[] | select(.type == "task" and ((.aliasOf // "") != ""))][0].id // ""' "$G")"
if [ -z "$alias_id" ]; then
  echo "fixture: the graph carries no alias task node to drift" >&2
  exit 2
fi
jq --arg id "$alias_id" '
  .nodes |= map(if .id == $id then .desc = "drifted: not the canonical description" else . end)
' "$G" >"$tmp/alias-desc.json" || {
  echo "fixture: could not drift the alias description" >&2
  exit 2
}
out=$(KG_GRAPH="$tmp/alias-desc.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
# The drift is the description alone, so the alias map still agrees with go-task:
# a case that accepted that FAIL would be watching the wrong check.
if [ $rc -eq 1 ] &&
  grep -qF 'alias task nodes point at a real task with the same desc' <<<"$out" &&
  ! grep -qF 'alias map disagrees with go-task' <<<"$out"; then
  echo "ok   alias with a drifted description refused, check named"
else
  echo "FAIL alias description: rc=$rc"; echo "$out" | tail -8; fail=1
fi
  exit $fail
) >"$tmp/case-10.out" 2>&1 &
case_keys+=("10")
case_pids+=("$!")

(
# 11. A citation marker rewrite. A `cites` edge is a literal marker in prose
# (`[[flake/policies.nix#id]]`), so rewording it leaves every page, node and other
# layer exactly where they were and empties this one: the graph then answers "who
# restates this rule" with nothing. Only the floor refuses it — an edge shape is
# satisfied by any number of edges, so the collapse is invisible to every schema
# check. One edge is kept so the collapse cannot be mistaken for an empty
# projection, and the two stats fields are recounted because the stats block is
# judged against the same graph.
if ! jq -e '[.edges[] | select(.type == "cites")] | length > 0' "$G" >/dev/null 2>&1; then
  echo "fixture: the graph carries no cites edge to collapse" >&2
  exit 2
fi
jq '([.edges[] | select(.type == "cites")][0]) as $keep
    | .edges |= (map(select(.type != "cites")) + [$keep])
    | .stats.edges = (.edges | length)
    | .stats.recordedEdges = ([.edges[] | select(has("evidence"))] | length)' \
  "$G" >"$tmp/cites-collapsed.json"
# `stats:` is only ever a failure line (the ok line reads "every stats field"),
# so asserting its absence proves the case isolates the floor.
out=$(KG_GRAPH="$tmp/cites-collapsed.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
if [ $rc -eq 1 ] &&
  grep -qF 'cites layer is populated' <<<"$out" &&
  ! grep -q 'stats:' <<<"$out"; then
  echo "ok   collapsed cites layer refused, floor named"
else
  echo "FAIL collapsed cites layer: rc=$rc"; echo "$out" | tail -8; fail=1
fi
  exit $fail
) >"$tmp/case-11.out" 2>&1 &
case_keys+=("11")
case_pids+=("$!")

(
# 12. The two parsed layers. `references` comes from the doc-to-doc link parser
# and `imports` from the module-path parser, so a changed link style or a quoted
# interpolation path stops the match without touching a node: the layer returns
# one edge, and every schema check still passes because a shape holds vacuously
# over a nearly-empty set, so only the floor refuses it. Both layers collapse in
# one case — one gate run must name each floor. One edge is kept in each so the
# case cannot be mistaken for an empty projection, and the stats are recounted
# because the stats block is judged against the same graph.
if ! jq -e '([.edges[] | select(.type == "references")] | length) > 0
            and ([.edges[] | select(.type == "imports")] | length) > 0' "$G" >/dev/null 2>&1; then
  echo "fixture: the graph carries no references or imports edge to collapse" >&2
  exit 2
fi
jq '([.edges[] | select(.type == "references")][0]) as $r
    | ([.edges[] | select(.type == "imports")][0]) as $i
    | .edges |= (map(select(.type != "references" and .type != "imports")) + [$r, $i])
    | .stats.edges = (.edges | length)
    | .stats.recordedEdges = ([.edges[] | select(has("evidence"))] | length)' \
  "$G" >"$tmp/floors-collapsed.json"
out=$(KG_GRAPH="$tmp/floors-collapsed.json" bash "$repo/scripts/task/kg-check.sh" 2>&1); rc=$?
missing=""
for needle in 'references layer is populated' 'imports layer is populated'; do
  grep -qF -- "$needle" <<<"$out" || missing="${missing}${missing:+, }${needle}"
done
# The collapse is the only drift, so exactly the two floor lines may fail: a third
# FAIL means the mutation disturbed something else and the case is watching more
# than the floors it exists to pin.
failures="$(grep -c '^FAIL' <<<"$out")"
if [ $rc -eq 1 ] && [ -z "$missing" ] && [ "$failures" -eq 2 ]; then
  echo "ok   collapsed references/imports layers refused, both floors named"
else
  echo "FAIL collapsed parser layers: rc=$rc failures=$failures missing=${missing:-none}"; echo "$out" | tail -8; fail=1
fi
  exit $fail
) >"$tmp/case-12.out" 2>&1 &
case_keys+=("12")
case_pids+=("$!")

(
# 13. The real graph passes.
if KG_GRAPH="$G" bash "$repo/scripts/task/kg-check.sh" >/dev/null 2>&1; then
  echo "ok   HEAD passes"
else
  echo "FAIL HEAD: gate refused the live graph"; fail=1
fi
  exit $fail
) >"$tmp/case-13.out" 2>&1 &
case_keys+=("13")
case_pids+=("$!")

for i in "${!case_keys[@]}"; do
  key="${case_keys[$i]}"
  wait "${case_pids[$i]}"
  rc=$?
  cat "$tmp/case-$key.out"
  if [ "$rc" -eq 2 ]; then
    echo "fixture: case $key could not run" >&2
    exit 2
  fi
  [ "$rc" -eq 0 ] || fail=1
done

[ $fail -eq 0 ] && echo "kg:test: all cases pass"
exit $fail
