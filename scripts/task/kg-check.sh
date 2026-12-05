#!/usr/bin/env bash
# kg-check.sh — the gate under the knowledge-graph query surface.
#
# Why it exists: `lib/knowledge-graph.nix` (the projection) and
# `scripts/task/kg-query.sh` (the patterns) are two halves of one contract, and
# nothing in the type system holds them together. Rename `from` to `source`, emit
# `hosts` instead of `host`, or drop the `label` field, and every pattern still
# exits **0 with an empty answer** — the exact silent failure the 0-vs-2 exit
# contract exists to prevent, one level down. A gate is the only thing that
# notices at commit time instead of at question time.
#
# Three layers, cheapest first:
#   1. schema   — required fields, unique ids, endpoints resolve, edge shapes
#                 (mentions: doc|skill -> host|skill; tagged: skill -> tag;
#                 references: doc -> doc; cites: doc|skill -> policy).
#   2. patterns — each query returns rows for an anchor DERIVED from the graph,
#                 result ids or rows are the expected shape, and the answer is
#                 cross-checked: everything `doc X` returns must list `doc:X`
#                 back. That reverse check is what catches a one-sided rename —
#                 each direction is a separate code path.
#   3. surface  — the nine task names still exist in `task --list-all --json`,
#                 the check-inventory rows are the graph's checks task surface,
#                 and a typo still fails with `error: "no_such_node"`.
#
# Cost: two `nix eval`s (~1 s warm; they read the projection and inventory and
# never build — no remote build budget is spent) plus ~30 jq/script calls.
# KG_QUERY, KG_TASKS_JSON and KG_CHECK_INVENTORY are fixture seams and stay unset
# in production. Exit 0 = clean, 1 = drift.
set -euo pipefail

# GIT_DIR is exported by commit hooks but GIT_WORK_TREE is not; under that
# env `rev-parse --show-toplevel` answers the -C dir itself, so clear both
# for the resolution (later `git -C $REPO` calls keep the inherited env).
REPO="$(env -u GIT_DIR -u GIT_WORK_TREE git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
Q="${KG_QUERY:-$REPO/scripts/task/kg-query.sh}"

fail=0
ok() { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# One resolution for the whole gate, through the shared resolver. KG_GRAPH (a
# mutated copy) makes it skip nix entirely, which is how the drift tests below
# are meant to be run.
. "${BASH_SOURCE[0]%/*}/lib/kg-graph.sh"
G="$(kg_graph_path)" || exit 1
[ -s "$G" ] || { echo "kg-check: no graph at $G" >&2; exit 1; }
export KG_GRAPH="$G"

check_seq=0
check() { # name, jq predicate
  local name="$1" expr="$2" idx
  check_seq=$((check_seq + 1))
  idx="$check_seq"
  (
    if jq -e "$expr" "$G" >/dev/null 2>&1; then
      printf 'ok    %s\n' "$name"
    else
      printf 'FAIL  %s\n' "$name"
      : >"$work/schema-fail.$idx"
    fi
  ) >"$work/schema-out.$idx" &
}
flush_checks() {
  local i
  wait
  for ((i = 1; i <= check_seq; i++)); do
    cat "$work/schema-out.$i" 2>/dev/null || true
    [ ! -f "$work/schema-fail.$i" ] || fail=1
  done
}

echo "== schema =="

idea_files="$( (ls "$REPO"/ideas/*.md 2>/dev/null || true) | wc -l | tr -d ' ')"
if schema_report=$(python3 - "$G" "$idea_files" <<'PYSCHEMA'
import json
import sys
from collections import Counter

path, idea_files = sys.argv[1], int(sys.argv[2])
with open(path) as f:
    graph = json.load(f)
nodes = graph.get("nodes", [])
edges = graph.get("edges", [])
stats = graph.get("stats", {})
node_ids = [n.get("id", "") for n in nodes]
node_by_id = {n.get("id", ""): n for n in nodes}
type_by_id = {n.get("id", ""): n.get("type") for n in nodes}
lines = []


def emit(ok, label):
    lines.append(("ok    " if ok else "FAIL  ") + label)


def edge_shape(kind, from_types, to_types):
    return all(
        type_by_id.get(e.get("from")) in from_types and type_by_id.get(e.get("to")) in to_types
        for e in edges
        if e.get("type") == kind
    )


def layer_count(*kinds):
    return sum(1 for e in edges if e.get("type") in kinds)

emit(len(nodes) >= 100 and len(edges) >= 100, "graph is non-trivial (>=100 nodes, >=100 edges)")
emit(
    all(
        isinstance(n.get("id"), str) and len(n.get("id", "")) > 0
        and isinstance(n.get("type"), str) and len(n.get("type", "")) > 0
        and isinstance(n.get("label"), str)
        for n in nodes
    ),
    "every node has id/type/label",
)
emit(len(node_ids) == len(set(node_ids)), "node ids are unique")

lan = {}
for n in nodes:
    if n.get("type") == "host" and n.get("lan_ip", ""):
        lan.setdefault(n["lan_ip"], []).append(n.get("label", ""))
dups = [(ip, sorted(labels)) for ip, labels in lan.items() if len(labels) > 1]
if dups:
    ip, labels = dups[0]
    emit(False, f"host lan_ip {ip} names {len(labels)} hosts: {', '.join(labels)}")
else:
    emit(True, "host lan_ip is claimed by at most one host")

emit(all("from" in e and "to" in e and "type" in e for e in edges), "every edge has from/to/type")
allowed_keys = {"type", "from", "to", "label", "evidence", "because"}
emit(all(not (set(e) - allowed_keys) for e in edges), "edges carry only type/from/to/label/evidence/because")
emit(all(len(e.get("label", "")) > 0 for e in edges if e.get("type") == "routes"), "routes edges carry a label")
emit(all(e.get("from") in node_by_id and e.get("to") in node_by_id for e in edges), "edge endpoints resolve to nodes")
allowed_types = {"mentions", "tagged", "references", "about", "imports", "cites", "derives", "supersedes", "routes", "runs-on", "serves"}
emit(all(e.get("type") in allowed_types for e in edges), "edge types are mentions|tagged|references|about|imports|cites|derives|supersedes|routes|runs-on|serves")
emit(layer_count("routes") >= 17, "routes layer is populated (>=17 edges)")
emit(
    all(
        ("task:" + n.get("aliasOf")) in node_by_id
        and node_by_id["task:" + n.get("aliasOf")].get("desc") == n.get("desc")
        for n in nodes
        if n.get("type") == "task" and n.get("aliasOf", "") != ""
    ),
    "alias task nodes point at a real task with the same desc",
)
emit(edge_shape("routes", {"doc", "skill"}, {"task"}), "routes: (doc|skill) -> task")
emit(edge_shape("cites", {"doc", "skill"}, {"policy"}), "cites: (doc|skill) -> policy")
emit(layer_count("cites") >= 20, "cites layer is populated (>=20 edges)")
emit(layer_count("references") >= 30, "references layer is populated (>=30 edges)")
emit(edge_shape("references", {"doc"}, {"doc"}), "references: doc -> doc")
emit(edge_shape("mentions", {"doc", "skill"}, {"host", "skill"}), "mentions: (doc|skill) -> (host|skill)")
emit(edge_shape("runs-on", {"service"}, {"host"}), "runs-on: service -> host")
emit(layer_count("runs-on") >= 100, "runs-on layer is populated (>=100 edges)")
emit(
    all(
        isinstance(n.get("host"), str) and len(n.get("host", "")) > 0 and "port" in n
        for n in nodes
        if n.get("type") == "service"
    ),
    "service nodes carry a host and a port field",
)
emit(edge_shape("tagged", {"skill"}, {"tag"}), "tagged: skill -> tag")
emit(edge_shape("imports", {"module"}, {"module"}), "imports: module -> module")
emit(layer_count("imports") >= 100, "imports layer is populated (>=100 edges)")
emit(
    all(
        type_by_id.get(e.get("from")) == "note" and type_by_id.get(e.get("to")) == "note"
        for e in edges
        if e.get("type") in {"derives", "supersedes"}
    ),
    "derives|supersedes: note -> note",
)
emit(layer_count("derives", "supersedes") >= 1, "lineage layer is populated (>=1 edge)")
emit(edge_shape("about", {"idea"}, {"doc", "host", "skill"}), "about: idea -> (doc|host|skill)")
emit(edge_shape("serves", {"capability"}, {"intent"}), "serves: capability -> intent")
emit(layer_count("serves") >= 6, "serves layer is populated (>=6 edges)")

ideas = sorted(n.get("id", "") for n in nodes if n.get("type") == "idea")
linked = {e.get("from") for e in edges if e.get("type") == "about"}
emit(not [i for i in ideas if i not in linked], "every idea names at least one entity")
idea_nodes = sum(1 for n in nodes if n.get("type") == "idea")
if idea_files == idea_nodes:
    emit(True, f"every ideas/*.md is a node ({idea_nodes})")
else:
    emit(False, f"ideas/*.md on disk ({idea_files}) != idea nodes in the graph ({idea_nodes})")

recount = {}
for key, typ in {
    "hosts": "host", "skills": "skill", "docs": "doc", "ideas": "idea", "notes": "note",
    "modules": "module", "services": "service", "policies": "policy",
    "tasks": "task", "capabilities": "capability", "intents": "intent",
}.items():
    recount[key] = sum(1 for n in nodes if n.get("type") == typ)
recount["edges"] = len(edges)
recount["recordedEdges"] = sum(1 for e in edges if "evidence" in e)
problems = []
for key, value in stats.items():
    if key not in recount:
        problems.append(f"{key} is not reconciled with a recount")
    elif recount[key] != value:
        problems.append(f"{key} says {value}, recount {recount[key]}")
if problems:
    for problem in problems:
        emit(False, "stats: " + problem)
else:
    emit(True, f"every stats field is its own recount ({len(stats)} fields)")

print("\n".join(lines))
PYSCHEMA
); then
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf '%s\n' "$line"
    case "$line" in FAIL*) fail=1 ;; esac
  done <<<"$schema_report"
else
  bad "schema scan could not run"
fi

echo "== patterns =="

# ask <pattern> [name] — JSON on stdout, non-zero on failure.
ask() { bash "$Q" "$@" --json 2>/dev/null; }

# rows <label> <pattern> [name] — asserts a non-empty answer and reports the
# count, then leaves the JSON in $LAST for the type/reverse checks below.
rows() {
  local label="$1"
  shift
  if ! LAST="$(ask "$@")"; then
    bad "$label (query failed)"
    LAST=""
    return 1
  fi
  local n
  n="$(jq -r '.count' <<<"$LAST")"
  if [ "$n" -gt 0 ]; then
    ok "$label ($n rows)"
  else
    bad "$label (0 rows)"
  fi
}

# Type checks run on whatever the pattern returned; a wrong prefix means the
# filter matched the wrong node kind, which is drift even with rows present.
expect_types() { # label, json, allowed-prefix-alt
  local label="$1" json="$2" allowed="$3"
  [ -n "$json" ] || return 0
  if jq -e --arg re "^($allowed):" \
    '[.results[]
      | (if type == "object" then (.id // "") elif type == "string" then . else "" end)
      | select(test($re) | not)] | length == 0' \
    <<<"$json" >/dev/null 2>&1; then
    ok "$label result types"
  else
    bad "$label result types"
  fi
}

# Anchors are derived, not hardcoded — except the two that exist by construction
# (a host from inventory.toml, a living document from lib/knowledge-graph.nix).
seed_json="$(jq -c '[
  ([.edges[] | select(.type == "mentions" and (.to | startswith("host:"))) | .to]
    | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^host:"; "")),
  ([.edges[] | select(.type == "mentions" and (.to | startswith("skill:"))) | .to]
    | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^skill:"; "")),
  ([.edges[] | select(.type == "tagged") | .to]
    | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^tag:"; "")),
  ([.edges[] | select(.type == "imports") | .to]
    | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^module:"; "")),
  ([.edges[] | select(.type == "routes") | .to]
    | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^task:"; ""))
]' "$G")"
seed_host="$(jq -r '.[0]' <<<"$seed_json")"
seed_skill="$(jq -r '.[1]' <<<"$seed_json")"
seed_tag="$(jq -r '.[2]' <<<"$seed_json")"
seed_module="$(jq -r '.[3]' <<<"$seed_json")"
seed_task="$(jq -r '.[4]' <<<"$seed_json")"

rows "host frieren (inventory anchor)" host frieren
HOST_JSON="$LAST"
# A host answers with the documents and skills that mention it and the services
# that run on it: the `runs-on` layer is what makes "what runs here" one query.
expect_types "host" "$HOST_JSON" 'doc|skill|service'

rows "doc AGENTS.md (living-doc anchor)" doc AGENTS.md
DOC_JSON="$LAST"
# A doc answers with four kinds of neighbour: the hosts and skills it mentions,
# the documents it links to (the `references` layer), and the rules it cites — the
# `cites` layer, which is what makes "who restates this rule" a query.
expect_types "doc" "$DOC_JSON" 'host|skill|doc|policy'

if [ -n "$seed_skill" ]; then
  rows "skill $seed_skill (derived anchor)" skill "$seed_skill"
  SKILL_JSON="$LAST"
  expect_types "skill" "$SKILL_JSON" 'doc|skill|tag'
else
  bad "skill: no skill mentioned anywhere (cannot derive an anchor)"
  SKILL_JSON=""
fi

if [ -n "$seed_tag" ]; then
  rows "tag $seed_tag (derived anchor)" tag "$seed_tag"
  TAG_JSON="$LAST"
  expect_types "tag" "$TAG_JSON" 'skill'
else
  bad "tag: no tagged edge in the graph (cannot derive an anchor)"
  TAG_JSON=""
fi

if [ -n "$seed_module" ]; then
  rows "module $seed_module (derived anchor)" module "$seed_module"
  expect_types "module" "$LAST" 'module'
else
  bad "module: no imports edge in the graph (cannot derive an anchor)"
fi

if [ -n "$seed_host" ]; then
  rows "comention $seed_host (derived anchor)" comention "$seed_host"
  CO_JSON="$LAST"
  expect_types "comention" "$CO_JSON" 'host'
  if [ -n "$CO_JSON" ] && jq -e --arg seed "host:$seed_host" \
    '[.results[] | select(.id == $seed)] | length == 0' <<<"$CO_JSON" >/dev/null 2>&1; then
    ok "comention excludes the seed host"
  else
    bad "comention returned the seed host itself"
  fi
else
  bad "comention: no host is mentioned by any document"
  CO_JSON=""
fi

# `task` is not a node-id answer: each row is a router label, a tab, then the
# doc or skill whose row routes to the task. Checking only that it answers
# leaves the row shape free to drift into another id list.
if [ -n "$seed_task" ]; then
  rows "task $seed_task (derived anchor)" task "$seed_task"
  TASK_JSON="$LAST"
  if [ -n "$TASK_JSON" ] && jq -e \
    '[.results[]
      | select(type != "string" or (split("\t") as $r
          | (($r | length) != 2 or $r[0] == "" or (($r[1] | test("^(doc|skill):")) | not))))]
     | length == 0' <<<"$TASK_JSON" >/dev/null 2>&1; then
    ok "task result rows"
  else
    bad "task result rows"
  fi
else
  bad "task: no routes edge in the graph (cannot derive an anchor)"
fi

# `blast` has its own JSON envelope, so rows() cannot judge it. The count must
# be non-zero and agree with the entity list; a silent empty closure is the
# failure this surface exists to make impossible.
if [ -n "$seed_host" ]; then
  if BLAST_JSON="$(ask blast "host:$seed_host")"; then
    blast_count="$(jq -r '.impacted_count // 0' <<<"$BLAST_JSON" 2>/dev/null)"
    if jq -e --arg target "host:$seed_host" \
      '.target == $target
       and (.impacted_count | type == "number" and . > 0)
       and (.impacted_entities | type == "array")
       and .impacted_count == (.impacted_entities | length)
       and ([.impacted_entities[] | select((.id // "") == "")] | length == 0)' \
      <<<"$BLAST_JSON" >/dev/null 2>&1; then
      ok "blast host $seed_host ($blast_count impacted)"
    else
      bad "blast result shape"
    fi
  else
    bad "blast host $seed_host (query failed)"
  fi
fi

# The reverse check: each direction is a separate jq program, so a rename on one
# side shows up here even though both sides still "answer".
if [ -n "$DOC_JSON" ]; then
  reverse_bad=0
  reverse_i=0
  jq -r '.results[] | if type == "object" then .id else . end' <<<"$DOC_JSON" 2>/dev/null >"$work/doc-reverse.ids" || true
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    kind="${id%%:*}"
    name="${id#*:}"
    case "$kind" in host | skill) ;; *) continue ;; esac
    reverse_i=$((reverse_i + 1))
    (
      if ! ask "$kind" "$name" | jq -e --arg d "doc:AGENTS.md" '.results | index($d)' >/dev/null 2>&1; then
        printf 'FAIL  reverse: doc AGENTS.md -> %s, but %s %s does not list it back\n' "$id" "$kind" "$name"
      fi
    ) >"$work/doc-reverse.$reverse_i" &
  done <"$work/doc-reverse.ids"
  wait
  for ((i = 1; i <= reverse_i; i++)); do
    if [ -s "$work/doc-reverse.$i" ]; then
      cat "$work/doc-reverse.$i"
      reverse_bad=1
      fail=1
    fi
  done
  [ "$reverse_bad" = 1 ] || ok "reverse consistency (doc AGENTS.md <-> its neighbours)"
fi

if [ -n "$TAG_JSON" ] && [ -n "$seed_tag" ]; then
  tag_reverse_bad=0
  tag_reverse_i=0
  jq -r '.results[]' <<<"$TAG_JSON" 2>/dev/null >"$work/tag-reverse.ids" || true
  while IFS= read -r id; do
    # A drifted answer can contain JSON nulls; they are not ids and must not be
    # reported as a broken reverse edge (they are already a type failure).
    case "$id" in "" | null) continue ;; esac
    tag_reverse_i=$((tag_reverse_i + 1))
    (
      if ! ask skill "${id#skill:}" | jq -e --arg t "tag:$seed_tag" '.results | index($t)' >/dev/null 2>&1; then
        printf 'FAIL  reverse: tag %s -> %s, but skill %s does not list it back\n' "$seed_tag" "$id" "${id#skill:}"
      fi
    ) >"$work/tag-reverse.$tag_reverse_i" &
  done <"$work/tag-reverse.ids"
  wait
  for ((i = 1; i <= tag_reverse_i; i++)); do
    if [ -s "$work/tag-reverse.$i" ]; then
      cat "$work/tag-reverse.$i"
      tag_reverse_bad=1
      fail=1
    fi
  done
  [ "$tag_reverse_bad" = 1 ] || ok "reverse consistency (tag <-> skills)"
fi

# stats must describe the same graph the patterns just read.
if want="$(jq -r '"\(.nodes | length) \(.nodes | map(select(.type == "host")) | length) \(.nodes | map(select(.type == "skill")) | length) \(.nodes | map(select(.type == "doc")) | length) \(.nodes | map(select(.type == "tag")) | length) \(.edges | length)"' "$G")" &&
  got="$(ask stats | jq -r '.results[0] | "\(.nodes) \(.hosts) \(.skills) \(.docs) \(.tags) \(.edges)"')"; then
  if [ "$want" = "$got" ]; then
    ok "stats pattern agrees with the projection ($got)"
  else
    bad "stats pattern disagrees: script '$got' vs graph '$want'"
  fi
else
  bad "stats pattern failed"
fi

echo "== surface =="

# The Taskfile is the agent-facing interface; a renamed task breaks callers even
# when the script still works.
# `--dir` matters: called from anywhere but the repo root, go-task finds no
# Taskfile and the surface check fails for a reason that has nothing to do with
# the graph (caught by running the drift tests from /tmp). KG_TASKS_JSON is the
# fixture-only copy of that answer.
tasks_json_ready=0
if [ -n "${KG_TASKS_JSON:-}" ]; then
  if jq -e '.tasks | type == "array"' "$KG_TASKS_JSON" >/dev/null 2>&1; then
    cp "$KG_TASKS_JSON" "$work/tasks.json"
    tasks_json_ready=1
  else
    bad "could not read KG_TASKS_JSON as a task list"
  fi
elif task --dir "$REPO" --list-all --json >"$work/tasks.json" 2>/dev/null; then
  tasks_json_ready=1
else
  bad "could not read \`task --list-all --json\`"
fi
if [ "$tasks_json_ready" = 1 ]; then
  jq -r '.tasks[].name' "$work/tasks.json" >"$work/task-names.txt"
  for t in host skill doc tag module comention stats blast task; do
    if grep -qx "ops:kg:$t" "$work/task-names.txt"; then
      ok "task ops:kg:$t exists"
    else
      bad "task ops:kg:$t is missing from the Taskfile"
    fi
  done
  # The graph's task nodes are the Taskfile's names and aliases, and nothing
  # else. yq and go-task parse the same YAML; a shard yq dropped, or an alias
  # list it read as a string, shows up as a set difference instead of a graph
  # that answers for a surface nobody can run.
  jq -r '.tasks[] | .name, (.aliases // [])[]' "$work/tasks.json" | sort -u >"$work/names.txt"
  jq -r '.nodes[] | select(.type == "task") | .id | sub("^task:"; "")' "$G" | sort -u >"$work/nodes.txt"
  if diff_out="$(diff -u "$work/names.txt" "$work/nodes.txt")"; then
    ok "task nodes are the Taskfile surface ($(wc -l <"$work/nodes.txt" | tr -d ' ') names and aliases)"
  else
    bad "task nodes disagree with go-task:"
    printf '%s\n' "$diff_out" | sed -n '3,12p' | sed 's/^/      /'
  fi

  # The alias map is the same claim in both directions: go-task reports which
  # name is an alias of which task, and each alias node must carry that aliasOf.
  jq -r '.tasks[] | select((.aliases // []) | length > 0) | .name as $c | .aliases[] | "\(.)\t\($c)"' \
    "$work/tasks.json" | sort >"$work/alias-want.txt"
  jq -r '.nodes[] | select(.type == "task" and ((.aliasOf // "") != "")) | "\(.id | sub("^task:"; ""))\t\(.aliasOf)"' \
    "$G" | sort >"$work/alias-got.txt"
  if diff -q "$work/alias-want.txt" "$work/alias-got.txt" >/dev/null; then
    ok "alias nodes carry their canonical task ($(wc -l <"$work/alias-got.txt" | tr -d ' '))"
  else
    bad "alias map disagrees with go-task: $(diff "$work/alias-want.txt" "$work/alias-got.txt" 2>&1 | head -4 | tr '\n' ' ')"
  fi
fi

# The check inventory is independent of the taskfiles. That independence is what
# catches the 2026-11 orphan-merge shape: the merge dropped task definitions,
# so the graph and go-task agreed with each other, while the inventory rows for
# those gates were still there. Compare canonical tasks only; aliases are a second
# spelling of a row, not inventory rows of their own. KG_CHECK_INVENTORY is the
# fixture-only TSV copy of `.#checkInventory.tsv`.
inventory_ready=0
if [ -n "${KG_CHECK_INVENTORY:-}" ]; then
  if [ -s "$KG_CHECK_INVENTORY" ]; then
    cp "$KG_CHECK_INVENTORY" "$work/check-inventory.tsv"
    inventory_ready=1
  else
    bad "could not read KG_CHECK_INVENTORY"
  fi
elif (cd "$REPO" && nix eval --raw .#checkInventory.tsv) >"$work/check-inventory.tsv" 2>/dev/null; then
  inventory_ready=1
else
  bad "could not read .#checkInventory.tsv"
fi
if [ "$inventory_ready" = 1 ]; then
  awk -F '\t' 'NF >= 2 { print $2 }' "$work/check-inventory.tsv" | sort -u >"$work/inventory-checks.txt"
  jq -r '.nodes[]
    | select(.type == "task" and ((.aliasOf // "") == ""))
    | .id | sub("^task:"; "")
    | select(startswith("checks:"))' "$G" | sort -u >"$work/graph-checks.txt"
  if diff -q "$work/inventory-checks.txt" "$work/graph-checks.txt" >/dev/null; then
    ok "check inventory rows are the graph checks task surface ($(wc -l <"$work/graph-checks.txt" | tr -d ' ') rows)"
  else
    bad "check inventory rows disagree with graph checks task nodes:"
    missing_nodes="$(comm -23 "$work/inventory-checks.txt" "$work/graph-checks.txt" | tr '\n' ' ')"
    extra_nodes="$(comm -13 "$work/inventory-checks.txt" "$work/graph-checks.txt" | tr '\n' ' ')"
    [ -z "$missing_nodes" ] || printf '      inventory rows with no graph task node: %s\n' "$missing_nodes"
    [ -z "$extra_nodes" ] || printf '      graph checks tasks with no inventory row: %s\n' "$extra_nodes"
  fi
fi

# A typo must fail, and it must fail in JSON when JSON was requested. Exit status
# is checked on the script, because go-task collapses every failure to 201.
if out="$(ask host friere)"; then
  bad "typo 'friere' did not fail (a misspelled name must not look like an empty answer)"
else
  rc=$?
  if [ "$rc" = 2 ]; then
    ok "typo exits 2"
  else
    bad "typo exits $rc (expected 2)"
  fi
  if jq -e '.error == "no_such_node"' <<<"$out" >/dev/null 2>&1; then
    ok "typo payload carries error:no_such_node"
  else
    bad "typo payload has no error field"
  fi
  # Suggestions come from node labels: if they vanish, the surface got worse even
  # though the failure is still loud.
  if jq -e '(.suggestions | length) > 0' <<<"$out" >/dev/null 2>&1; then
    ok "typo suggests near matches"
  else
    bad "typo returned no suggestions (labels missing?)"
  fi
fi

# Blast is deliberately prefix-only. A bare target used to exit 0 with an empty
# target, and an unknown target could die in the suggestion pipeline as 141;
# both read as transport failure rather than the input contract they violate.
bare_blast="${seed_host:-frieren}"
if out="$(ask blast "$bare_blast")"; then
  bad "bare blast target did not fail"
else
  rc=$?
  if [ "$rc" = 2 ]; then
    ok "bare blast exits 2"
  else
    bad "bare blast exits $rc (expected 2)"
  fi
fi

if out="$(ask blast host:kg-check-no-such-node)"; then
  bad "blast typo did not fail"
else
  rc=$?
  if [ "$rc" = 2 ]; then
    ok "blast typo exits 2"
  else
    bad "blast typo exits $rc (expected 2)"
  fi
  if jq -e '.error == "no_such_node"' <<<"$out" >/dev/null 2>&1; then
    ok "blast typo payload carries error:no_such_node"
  else
    bad "blast typo payload has no error field"
  fi
fi

echo
if [ "$fail" = 0 ]; then
  echo "kg-check: ok — schema, patterns, and the task surface all agree"
else
  echo "kg-check: DRIFT — see the FAIL lines above"
fi
exit "$fail"
