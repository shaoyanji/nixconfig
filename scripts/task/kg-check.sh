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

check() { # name, jq predicate
  local name="$1" expr="$2"
  if jq -e "$expr" "$G" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}

echo "== schema =="

# A projection that silently stopped reading files still exits 0; the floor is
# what turns "the graph came back nearly empty" into a failed gate.
check "graph is non-trivial (>=100 nodes, >=100 edges)" \
  '(.nodes | length) >= 100 and (.edges | length) >= 100'

check "every node has id/type/label" \
  'all(.nodes[];
       (.id | type == "string" and length > 0)
       and (.type | type == "string" and length > 0)
       and (.label | type == "string"))'

check "node ids are unique" \
  '(.nodes | map(.id) | length) == (.nodes | map(.id) | unique | length)'

# A host's lan_ip is a machine's identity on the LAN, not a label: one address on
# two host nodes is the fcaae9aa shape, where diogenes was registered by copying
# bitlockerpremium's row and `ops:kg:host` answered for one machine with two
# owners while every other layer stayed green. Hosts carrying no address (the
# tailnet-only and DHCP hosts, `""`) are not claims, so they never collide —
# refusing empty would fail every sweep on a fleet where most hosts carry none.
dup_lan="$(jq -r '
  [.nodes[] | select(.type == "host" and ((.lan_ip // "") != ""))]
  | group_by(.lan_ip)
  | map(select(length > 1)
        | "host lan_ip \(.[0].lan_ip) names \(length) hosts: \(map(.label) | sort | join(", "))")
  | .[0] // ""' "$G" 2>/dev/null)"
if [ -z "$dup_lan" ]; then
  ok "host lan_ip is claimed by at most one host"
else
  bad "$dup_lan"
fi

check "every edge has from/to/type" \
  'all(.edges[]; has("from") and has("to") and has("type"))'

# The edge property set is closed. `routes` carries the playbook row's label and
# a lineage edge carries the evidence tier it recorded plus the `because` that
# justifies departing from its relation's default; both are read by `admit` and
# written to the graph database. Any other property is a field no pattern reads,
# i.e. data that looks queryable and is not.
check "edges carry only type/from/to/label/evidence/because" \
  'all(.edges[]; ((keys - ["type", "from", "to", "label", "evidence", "because"]) | length) == 0)'

check "routes edges carry a label" \
  'all(.edges[]; if .type == "routes" then ((.label // "") | length) > 0 else true end)'

# NB: inside `all(GEN; COND)` the input of COND is the element, and an `as`
# binding belongs in COND, not in GEN — `all(.edges[] as $e; …)` is a syntax
# error and silently failed this check the first time round.
check "edge endpoints resolve to nodes" \
  '(.nodes | map({(.id): true}) | add) as $n
   | all(.edges[]; (.from as $f | .to as $t | $n[$f] != null and $n[$t] != null))'

check "edge types are mentions|tagged|references|about|imports|cites|derives|supersedes|routes|runs-on|serves" \
  'all(.edges[]; .type == "mentions" or .type == "tagged" or .type == "references" or .type == "about" or .type == "imports" or .type == "cites" or .type == "derives" or .type == "supersedes" or .type == "routes" or .type == "runs-on" or .type == "serves")'

check "routes layer is populated (>=17 edges)" \
  '([.edges[] | select(.type == "routes")] | length) >= 17'

# An alias is a second name for a task that exists, so it must point at a node
# carrying the same description. An alias whose canonical vanished still answers
# `task <alias>` on the command line while the graph answers nothing.
check "alias task nodes point at a real task with the same desc" \
  '(.nodes | map({(.id): .}) | add) as $n
   | all(.nodes[];
         if .type == "task" and ((.aliasOf // "") != "") then
           ($n["task:" + .aliasOf] != null and $n["task:" + .aliasOf].desc == .desc)
         else true end)'

# A route is a table row naming the task it runs: prose points at the command,
# never the reverse. The task must be a compiled node, not a string the row got
# away with.
check "routes: (doc|skill) -> task" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "routes" then true
         else (.from as $f | .to as $to
               | ($t[$f] == "doc" or $t[$f] == "skill") and $t[$to] == "task")
         end)'

# A citation is the one edge quoting `flake/policies.nix#id`: prose points at the
# rule, never the reverse. If a doc or skill could SOURCE a policy, the graph
# would be claiming a rule lives in prose, which is the thing this layer denies.
check "cites: (doc|skill) -> policy" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "cites" then true
         else (.from as $f | .to as $to
               | ($t[$f] == "doc" or $t[$f] == "skill") and $t[$to] == "policy")
         end)'

# The layer can collapse to zero without anything else looking wrong: the marker
# is a literal string, so a reworded citation leaves every page in place and the
# edges gone. The floor makes that a failure.
check "cites layer is populated (>=20 edges)" \
  '([.edges[] | select(.type == "cites")] | length) >= 20'

# The doc-to-doc layer is the one relation that needs a parser rather than a token
# scan, so it is the one that can silently return zero: a wrong regex, a changed
# link style or a doc-set edit all leave every other check green. The floor is
# measured at 61 edges; 30 fails on a collapsed parser without tripping on prose.
check "references layer is populated (>=30 edges)" \
  '([.edges[] | select(.type == "references")] | length) >= 30'

check "references: doc -> doc" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "references" then true
         else (.from as $f | .to as $to | $t[$f] == "doc" and $t[$to] == "doc")
         end)'

check "mentions: (doc|skill) -> (host|skill)" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "mentions" then true
         else (.from as $f | .to as $to
               | ($t[$f] == "doc" or $t[$f] == "skill")
                 and ($t[$to] == "host" or $t[$to] == "skill"))
         end)'

check "runs-on: service -> host" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "runs-on" then true
         else (.from as $f | .to as $to | $t[$f] == "service" and $t[$to] == "host")
         end)'

check "runs-on layer is populated (>=100 edges)" \
  '([.edges[] | select(.type == "runs-on")] | length) >= 100'

check "service nodes carry a host and a port field" \
  'all(.nodes[];
       if .type == "service" then
         (.host | type == "string" and length > 0) and has("port")
       else true end)'

check "tagged: skill -> tag" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "tagged" then true
         else (.from as $f | .to as $to | $t[$f] == "skill" and $t[$to] == "tag")
         end)'

# A draft names the entities it is about, and only those: the edge shape is the
# whole point of the layer, so a stray `about -> tag:` or an idea pointing at an
# idea fails here rather than answering a query nobody meant to ask.
check "imports: module -> module" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "imports" then true
         else (.from as $f | .to as $to | $t[$f] == "module" and $t[$to] == "module")
         end)'

# The import layer is the one that can return zero without anything else looking
# wrong: a changed path style (quoted interpolation, an `imports = map (…)`) leaves
# every other check green. Measured at 460 imports edges on this tree; the floor
# is what makes a silent parser collapse fail.
check "imports layer is populated (>=100 edges)" \
  '([.edges[] | select(.type == "imports")] | length) >= 100'

# A lineage edge is a claim two notes make about each other, and it is the only
# edge whose both ends are the same type. `derives` is SCHEMA's `from`; the name
# differs because `from` reads as a field in every query that prints an edge.
check "derives|supersedes: note -> note" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if (.type != "derives" and .type != "supersedes") then true
         else (.from as $f | .to as $to | $t[$f] == "note" and $t[$to] == "note")
         end)'

# The lineage layer is populated by construction — AGENTS.nix ships notes with
# `from` and `supersedes` — so zero edges means the emitter stopped reading them.
check "lineage layer is populated (>=1 edge)" \
  '([.edges[] | select(.type == "derives" or .type == "supersedes")] | length) >= 1'

check "about: idea -> (doc|host|skill)" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "about" then true
         else (.from as $f | .to as $to
               | $t[$f] == "idea"
                 and ($t[$to] == "doc" or $t[$to] == "host" or $t[$to] == "skill"))
         end)'

# `serves` ties a capability lane to the intents it posted under: the xs
# `source` field resolved against flake/intents.nix. Both ends typed so an
# emitter change cannot silently re-point the layer at a different pair.
check "serves: capability -> intent" \
  '(.nodes | map({(.id): .type}) | add) as $t
   | all(.edges[];
         if .type != "serves" then true
         else (.from as $f | .to as $to | $t[$f] == "capability" and $t[$to] == "intent")
         end)'

# The layer is populated by construction — every posting lane is declared — so
# zero edges means the projection stopped reading the turn snapshot.
check "serves layer is populated (>=6 edges)" \
  '([.edges[] | select(.type == "serves")] | length) >= 6'

# A draft with no entities is a file the projection read and got nothing out of —
# exactly the failure the frontmatter parser has. It is not a style opinion:
# every draft `dev:blog:draft` writes has at least one seed.
check "every idea names at least one entity" \
  '(.nodes | map(select(.type == "idea") | .id) | sort) as $ideas
   | ([.edges[] | select(.type == "about") | .from] | unique) as $linked
   | ($ideas - $linked) | length == 0'

# The file count is the independent witness: the graph says how many drafts it
# parsed, the tree says how many exist. A parser that skipped a shape (a quoted
# list item, a CRLF checkout) shows up as a number that disagrees, not as a
# quietly smaller graph. The `.md` filter matches `ideas/*.md` only — the
# projection is non-recursive, so neither is this.
idea_files="$(ls "$REPO"/ideas/*.md 2>/dev/null | wc -l | tr -d ' ')"
idea_nodes="$(jq -r '[.nodes[] | select(.type == "idea")] | length' "$G")"
if [ "$idea_files" = "$idea_nodes" ]; then
  ok "every ideas/*.md is a node ($idea_nodes)"
else
  bad "ideas/*.md on disk ($idea_files) != idea nodes in the graph ($idea_nodes)"
fi

# The stats block is quoted without running a query — `kg-ask stats`, `task
# ops:kg` and the published sites (lib/aki-site.nix, lib/delphi-site.nix) print
# these numbers — so each field must be the count of what it names. Six of
# thirteen used to be reconciled here: `notes` was compared against nothing while
# its own expression walks the note entries rather than the node emitter, and
# `recordedEdges`, the evidence denominator the epistemics read, was checked by
# nothing at all. The recount reads nodes and edges only, and a field with no
# recount fails too, so a new stat cannot ship unmeasured.
stats_bad="$(jq -r '
  .nodes as $nodes
  | .edges as $edges
  | ({hosts: "host", skills: "skill", docs: "doc", ideas: "idea", notes: "note",
      modules: "module", services: "service", policies: "policy",
      tasks: "task", capabilities: "capability", intents: "intent"}
     | to_entries
     | map(. as $t
           | {key: $t.key,
              value: ([$nodes[] | select(.type == $t.value)] | length)})
     | from_entries
     + {edges: ($edges | length),
        recordedEdges: ([$edges[] | select(has("evidence"))] | length)}) as $recount
  | [.stats | to_entries[]
      | .key as $k
      | .value as $v
      | if ($recount | has($k) | not) then "\($k) is not reconciled with a recount"
        elif $recount[$k] != $v then "\($k) says \($v), recount \($recount[$k])"
        else empty end]
  | .[]' "$G" 2>/dev/null)" || stats_bad="the recount could not be computed"
if [ -z "$stats_bad" ]; then
  ok "every stats field is its own recount ($(jq -r '.stats | length' "$G") fields)"
else
  while IFS= read -r line; do bad "stats: $line"; done <<<"$stats_bad"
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
seed_host="$(jq -r '[.edges[] | select(.type == "mentions" and (.to | startswith("host:"))) | .to]
  | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^host:"; "")' "$G")"
seed_skill="$(jq -r '[.edges[] | select(.type == "mentions" and (.to | startswith("skill:"))) | .to]
  | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^skill:"; "")' "$G")"
seed_tag="$(jq -r '[.edges[] | select(.type == "tagged") | .to]
  | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^tag:"; "")' "$G")"
seed_module="$(jq -r '[.edges[] | select(.type == "imports") | .to]
  | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^module:"; "")' "$G")"
seed_task="$(jq -r '[.edges[] | select(.type == "routes") | .to]
  | group_by(.) | sort_by(-length) | last | .[0] // "" | sub("^task:"; "")' "$G")"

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
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    kind="${id%%:*}"
    name="${id#*:}"
    case "$kind" in host | skill) ;; *) continue ;; esac
    if ! ask "$kind" "$name" | jq -e --arg d "doc:AGENTS.md" '.results | index($d)' >/dev/null 2>&1; then
      bad "reverse: doc AGENTS.md -> $id, but $kind $name does not list it back"
      reverse_bad=1
    fi
  done < <(jq -r '.results[] | if type == "object" then .id else . end' <<<"$DOC_JSON" 2>/dev/null || true)
  [ "$reverse_bad" = 1 ] || ok "reverse consistency (doc AGENTS.md <-> its neighbours)"
fi

if [ -n "$TAG_JSON" ] && [ -n "$seed_tag" ]; then
  tag_reverse_bad=0
  while IFS= read -r id; do
    # A drifted answer can contain JSON nulls; they are not ids and must not be
    # reported as a broken reverse edge (they are already a type failure).
    case "$id" in "" | null) continue ;; esac
    if ! ask skill "${id#skill:}" | jq -e --arg t "tag:$seed_tag" '.results | index($t)' >/dev/null 2>&1; then
      bad "reverse: tag $seed_tag -> $id, but skill ${id#skill:} does not list it back"
      tag_reverse_bad=1
    fi
  done < <(jq -r '.results[]' <<<"$TAG_JSON" 2>/dev/null || true)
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
  for t in host skill doc tag module comention stats blast task; do
    if jq -e --arg n "ops:kg:$t" '.tasks | map(.name) | index($n)' "$work/tasks.json" >/dev/null 2>&1; then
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
