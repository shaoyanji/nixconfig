# notes-doc.jq — shape the shim's GET /v1/notes fold like the compiled
# .#agentsNotes document, so scripts/task/notes.sh reads the same fields it
# always read.
#
# Input:  {"count": n, "scanned": n, "truncated": bool, "events": [...]}
#         each event is the newest version of one note (from the xs topic
#         agent.notes, folded by the shim).
# Output: {notes, lineage, byHost, byModule, byTask, byDoc, counts}
#
# The claim map mirrors noteClaims in flake/epistemics.nix; the corpus rules
# (references exist, lineage is closed) stay in lib/agents-notes.nix.

def claim_of:
  {
    decision: "decision",
    proposal: "decision",
    open: "project-fact",
    experiment: "project-fact",
    handoff: "procedure",
    reference: "definition"
  }[. // ""];

def line_count: if . == "" then 0 else (rtrimstr("\n") | split("\n") | length) end;

# Order-preserving dedupe: jq's `unique` sorts, and the compiled document keeps
# the order a note lists its parents in.
def uniq: reduce .[] as $x ([]; if index($x) != null then . else . + [$x] end);

# Transitive parents. A cycle comes back to the seed and terminates on `acc`.
def closure($parents; $id):
  {acc: [], q: ($parents[$id] // [])}
  | until(.q == [];
      .q[0] as $p
      | .q = .q[1:]
      | if (.acc | index($p)) != null then .
        else .acc += [$p]
          | .acc as $acc
          | .q += (($parents[$p] // []) | map(select(. as $x | ($acc | index($x)) == null)))
        end)
  | .acc;

def index_of($entries; $key):
  reduce ($entries | keys[]) as $id ({};
    reduce $entries[$id].refs[$key][] as $v (.;
      .[$v] = ((.[$v] // []) + [$id])));

def open_statuses: ["PROPOSED", "ACCEPTED", "IN FLIGHT", "BLOCKED", "OPEN"];

# `keys` sorts, matching genAttrs attrNames, so index lists stay ordered.
(reduce (.events // [])[] as $e ({}; if has($e.note) then . else .[$e.note] = $e end)) as $raw
| ($raw | keys) as $ids
| ($ids | map(. as $id | {
    key: $id,
    value: ((($raw[$id].from // []) + ($raw[$id].supersedes // [])) | uniq
      | map(select(. as $p | $ids | index($p) != null)))
  }) | from_entries) as $parents
| ($ids | map(. as $id | {key: $id, value: closure($parents; $id)}) | from_entries) as $ancestors
# Invert the ancestor closure in one pass. The direct scan
# `select(($ancestors[$d] | index($id)) != null)` inside $ids is O(notes^2)
# and was 1.06 s of the 1.4 s notes show; this reduce is O(edges) and 94 ms.
| (reduce ($ids[]) as $d ({};
    reduce $ancestors[$d][] as $a (.; .[$a] = ((.[$a] // []) + [$d])))) as $desc
| (reduce ($ids[]) as $d ({};
    reduce (($raw[$d].supersedes // [])[]) as $s (.; .[$s] = ((.[$s] // []) + [$d])))) as $repl
| ($ids | map(. as $id | ($raw[$id]) as $n
    | ($n.refs // {}) as $r
    | {
        key: $id,
        value: {
          id: $id,
          title: $n.title,
          kind: $n.kind,
          claim: ($n.kind | claim_of),
          evidence: "asserted",
          status: $n.status,
          priority: ($n.priority // null),
          date: ($n.date // null),
          summary: $n.summary,
          refs: {
            hosts: ($r.hosts // []),
            modules: ($r.modules // []),
            tasks: ($r.tasks // []),
            docs: ($r.docs // [])
          },
          links: ($n.links // []),
          from: ($n.from // []),
          supersedes: ($n.supersedes // []),
          ancestors: $ancestors[$id],
          descendants: ($desc[$id] // []),
          replacedBy: ($repl[$id] // []),
          leaf: (($r.hosts // []) + ($r.modules // []) + ($r.tasks // []) + ($r.docs // []) | length) == 0,
          lines: ($n.body | line_count),
          body: $n.body
        }
      }) | from_entries) as $entries
| {
    notes: $entries,
    lineage: ($entries | map_values({from, supersedes, ancestors, descendants, replacedBy})),
    byHost: index_of($entries; "hosts"),
    byModule: index_of($entries; "modules"),
    byTask: index_of($entries; "tasks"),
    byDoc: index_of($entries; "docs"),
    counts: {
      total: ($ids | length),
      open: ([$entries[] | select(.status as $s | open_statuses | index($s) != null)] | length),
      leaves: ([$entries[] | select(.leaf)] | length),
      lineageEdges: ([$entries[] | (.from | length) + (.supersedes | length)] | add // 0),
      withLineage: ([$entries[] | select((.ancestors | length) > 0)] | length),
      byKind: (reduce ($entries[] | .kind) as $k ({}; .[$k] = ((.[$k] // 0) + 1))),
      byClaim: (reduce ($entries[] | .claim) as $c (
          (["decision", "project-fact", "procedure", "definition"]
            | map({key: ., value: 0}) | from_entries);
          .[$c] = ((.[$c] // 0) + 1))),
      byStatus: (reduce ($entries[] | .status) as $s (
          (["PROPOSED", "ACCEPTED", "IN FLIGHT", "DELIVERED", "CLOSED", "SUPERSEDED", "REJECTED", "BLOCKED", "OPEN"]
            | map({key: ., value: 0}) | from_entries);
          .[$s] = ((.[$s] // 0) + 1)))
    }
  }
