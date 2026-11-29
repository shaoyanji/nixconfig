#!/usr/bin/env bash
# notes.sh — query the AGENTS.nix note projection (lib/agents-notes.nix).
#
# AGENTS.nix is the compiled home for the decisions, queue and design studies
# that used to be ARCHITECTURE.md / TODO.md / HANDOFF.md / EXPERIMENTS.md. This
# script is the human surface over `.?submodules=1#agentsNotes.json`; the machine surface is
# `nix eval .?submodules=1#agentsNotes.index` or `nix eval --json .?submodules=1#agentsNotes.json`.
#
# Usage: notes.sh list [STATUS] [KIND] [CLAIM] [EVIDENCE] | claims | show ID | near Q [LIMIT]
#        | lineage ID | host HOST | module PATH | task TASK | doc DOC | search Q
# Env: FORMAT=json emits records; FORMAT=line prints one k=v line, not a table.
#
# `near` is the novel-task entry: it ranks notes against an intent so an agent
# that has never seen this repo can ask "has something like this been tried?"
# before writing. `lineage` is design provenance in both directions — where a
# note came from and what came out of it — and it is a LOOKUP, not a walk:
# lib/agents-notes.nix compiles the transitive closure, so a query costs jq.
set -euo pipefail

REPO="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd "$REPO"

MODE="${1:-list}"
shift 2>/dev/null || true

err="$(mktemp)"
trap 'rm -f "$err"' EXIT

# Through the eval cache: this is the first thing a novel task reads (`near`,
# `:host`, `:module`), the document is 1 MB, and a full evaluation was 231 ms on
# delphi where a warm traced read is 17 ms. The value is identical —
# `checks:kg:iets` includes this attribute.
# shellcheck source=lib/iets.sh
. scripts/task/lib/iets.sh
cache="${XDG_CACHE_HOME:-$HOME/.cache}/nixconfig"
rev="$(git rev-parse --short HEAD 2>/dev/null || echo untracked)"
digest="clean"
if ! git diff HEAD --quiet -- . 2>/dev/null; then
  digest="$(git diff HEAD -- . 2>/dev/null | sha1sum | cut -c1-12)"
fi
notes_cache="$cache/agents-notes-$rev-$digest.json"
if [ ! -s "$notes_cache" ]; then
  mkdir -p "$cache"
  tmpdata=$(mktemp "$cache/agents-notes.XXXXXX")
  if ! iets_eval_json .?submodules=1#agentsNotes >"$tmpdata" 2>"$err"; then
    rm -f "$tmpdata"
    cat "$err" >&2
    echo "notes: could not evaluate .?submodules=1#agentsNotes" >&2
    exit 1
  fi
  mv "$tmpdata" "$notes_cache"
  find "$cache" -maxdepth 1 -name 'agents-notes-*.json' -type f -mtime +7 -delete 2>/dev/null || true
fi
data=$(cat "$notes_cache")

# Status order for RANKING only: live work first, a solved area last. Relevance
# dominates, so this tie-break rarely decides anything — it exists so two equally
# relevant notes do not sort by id.
srank='{"IN FLIGHT":0,"OPEN":1,"ACCEPTED":2,"PROPOSED":3,"BLOCKED":4,"DELIVERED":5,"CLOSED":5,"REJECTED":6,"SUPERSEDED":7}'
open_ids='["PROPOSED","ACCEPTED","IN FLIGHT","BLOCKED","OPEN"]'

print_ids() {
  local list="$1"
  local n
  n="$(jq 'length' <<<"$list")"
  if [ "$n" -eq 0 ]; then
    echo "no matching notes"
    return 0
  fi
  if [ "${FORMAT:-}" = "json" ]; then
    jq --argjson ids "$list" '.notes | with_entries(select(.key as $k | $ids | index($k)))' <<<"$data"
    return 0
  fi
  if [ "${FORMAT:-}" = "line" ]; then
    printf 'mode=%s matches=%s open=%s\n' "$MODE" "$n" "$(jq --argjson ids "$list" --argjson open "$open_ids" '[.notes | to_entries[] | select(.key as $k | $ids | index($k)) | select(.value.status as $s | $open | index($s) != null)] | length' <<<"$data")"
    return 0
  fi
  printf '%-28s %-11s %-10s %-19s %s\n' "ID" "STATUS" "KIND" "CLAIM" "TITLE"
  jq -r --argjson ids "$list" '
    .notes
    | with_entries(select(.key as $k | $ids | index($k)))
    | to_entries
    | sort_by(.value.status, .value.id)
    | .[]
    | [.key, .value.status, .value.kind, (.value.claim // "-"), .value.title] | @tsv
  ' <<<"$data" | while IFS=$'\t' read -r id status kind claim title; do
    printf '%-28s %-11s %-10s %-19s %s\n' "$id" "$status" "$kind" "$claim" "$title"
  done
}

case "$MODE" in
  list)
    status="${1:-}"
    kind="${2:-}"
    claim="${3:-}"
    evidence="${4:-}"
    list="$(jq -c --arg s "$status" --arg k "$kind" --arg c "$claim" --arg e "$evidence" '
      [.notes | to_entries[]
       | select($s == "" or .value.status == $s)
       | select($k == "" or .value.kind == $k)
       | select($c == "" or .value.claim == $c)
       | select($e == "" or .value.evidence == $e)
       | .key]
    ' <<<"$data")"
    print_ids "$list"
    ;;
  show)
    id="${1:-}"
    if [ -z "$id" ]; then
      echo "usage: notes.sh show ID=<id>   (see: notes.sh list)" >&2
      exit 2
    fi
    if ! jq -e --arg id "$id" '.notes[$id] != null' <<<"$data" >/dev/null; then
      echo "notes: no note '$id' (near matches:)" >&2
      jq -r --arg id "$id" '.notes | keys[] | select(test($id; "i"))' <<<"$data" | head -8 >&2
      exit 1
    fi
    if [ "${FORMAT:-}" = "json" ]; then
      jq --arg id "$id" '.notes[$id]' <<<"$data"
      exit 0
    fi
    if [ "${FORMAT:-}" = "line" ]; then
      jq -r --arg id "$id" '.notes[$id] | "mode=show id=\($id) status=\(.status) kind=\(.kind) claim=\(.claim // "-") evidence=\(.evidence // "-")"' <<<"$data"
      exit 0
    fi
    jq -r --arg id "$id" '
      .notes[$id]
      | "\(.title)",
        "",
        "\(.status)\(if .priority then " · \(.priority)" else "" end) · \(.kind)\(if .claim then " · claim \(.claim)/\(.evidence)" else "" end)\(if .date then " · \(.date)" else "" end)",
        "",
        .summary,
        (if (.refs.hosts + .refs.modules + .refs.tasks + .refs.docs) | length > 0
         then "", "refs:",
           (if (.refs.hosts | length) > 0 then "  hosts:   \(.refs.hosts | join(", "))" else empty end),
           (if (.refs.modules | length) > 0 then "  modules: \(.refs.modules | join(", "))" else empty end),
           (if (.refs.tasks | length) > 0 then "  tasks:   \(.refs.tasks | join(", "))" else empty end),
           (if (.refs.docs | length) > 0 then "  docs:    \(.refs.docs | join(", "))" else empty end)
         else empty end),
        (if (.from + .supersedes + .replacedBy + .descendants | length) > 0
         then "",
           (if (.from | length) > 0 then "from:        \(.from | join(", "))" else empty end),
           (if (.supersedes | length) > 0 then "supersedes:  \(.supersedes | join(", "))" else empty end),
           (if (.replacedBy | length) > 0 then "replaced by: \(.replacedBy | join(", "))" else empty end),
           (if ((.descendants - .replacedBy) | length) > 0 then "led to:      \((.descendants - .replacedBy) | join(", "))" else empty end),
           (if (.ancestors | length) > 0 then "ancestry:    \(.ancestors | join(" <- "))" else empty end)
         else empty end),
        (if (.links | length) > 0 then "", "related: \(.links | join(", "))" else empty end),
        (if .body != "" then "", .body else empty end)
    ' <<<"$data"
    ;;
  near)
    q="${1:-}"
    limit="${2:-8}"
    [ -n "$q" ] || { echo "usage: notes.sh near Q=<intent> [LIMIT]" >&2; exit 2; }
    # One scorer, one formatter. The ranking program runs once; the table is a
    # projection of its output, so `FORMAT=json` and the default cannot disagree
    # about what ranks first.
    hits="$(jq -c --arg q "$q" --argjson limit "$limit" --argjson srank "$srank" '
      # Intent queries are sentences. Without a stopword list, "the"/"on"/"are"
      # count as matches and `matched/total` stops meaning anything — a thermal
      # note ranked 5/7 for "builds are too slow on the laptop" purely on noise.
      def stop: {a:1, an:1, and:1, are:1, as:1, at:1, be:1, but:1, by:1, can:1,
                 do:1, does:1, for:1, from:1, how:1, i:1, if:1, in:1, into:1, is:1,
                 it:1, its:1, me:1, my:1, need:1, of:1, on:1, or:1, should:1, so:1,
                 that:1, the:1, then:1, there:1, this:1, to:1, too:1, want:1, we:1,
                 what:1, when:1, why:1, with:1, you:1};
      # Both forms: the compound (`build-routing`, `nix-eval` are real names) and
      # its words. Compound-only tokenising is why a note titled "Build-routing
      # guard" did not match the query word "builds" — a title match scored as
      # nothing, so a body-only false positive outranked it.
      def toks: ascii_downcase
                | [(scan("[a-z0-9][a-z0-9:_./-]*")), (scan("[a-z0-9]+"))]
                | unique
                | map(. as $t | select(stop | has($t) | not));
      # A field token equal to a query token, or one a 4+ char prefix of the
      # other: `near_tok` is that relation, and it is applied only to query
      # tokens that CONTAIN a separator (a path, a note id, `ops:notes`). Those
      # are the tokens `\b` cannot see exactly — `\bnix\-cache` also matches
      # inside `nix-cache-info`, which no field token ever did — and tokenising
      # the four fields costs 350 ms, which a prose intent does not pay because
      # it has no such token.
      # The replacement needs THREE backslashes before the capture
      # (`\\\(.c)`): with two the separator is replaced by the literal text
      # `\\(.c)` and every path token silently stops matching.
      def rx: gsub("(?<c>[.\\+*?\\[\\](){}|^$/])"; "\\\(.c)");
      def sep($t): $t | test("[:_./-]");
      def near_tok($q; $t):
        ($q | length) as $ql | ($t | length) as $tl
        | ($t == $q)
          or ($ql >= 4 and $tl >= 4 and (($t | startswith($q)) or ($q | startswith($t))));
      def pre($t):
        if ($t | length) > 4
        then [range(4; ($t | length)) as $n | $t[:$n]]
             | map(. as $p | select(stop | has($p) | not))
        else [] end;
      # For a PLAIN word token the relation above IS `\b`: every `[a-z0-9]+` run
      # is a token, so a match at a word start is a field token that starts with
      # it, and `pre` covers a field token the query token starts with. Measured
      # 2026-11-07: the tokeniser removed from this path is the whole cost of the
      # query, 349 ms against 130 ms for the heaviest intent. `gsub("_"; " ")` in
      # `fields` because `\b` counts `_` as a word character and `toks` does not.
      def strong_hit($s; $t):
        (if ($t | length) >= 4
         then ($s | test("\\b" + ($t | rx); "i"))
         else ($s | test("\\b" + ($t | rx) + "\\b"; "i")) end)
        or any(pre($t)[]; . as $p | ($s | test("\\b" + ($p | rx) + "\\b"; "i")));
      def fields($id; $n): [
        ($id | gsub("_"; " ")),
        ($n.title | gsub("_"; " ")),
        ($n.summary | gsub("_"; " ")),
        (($n.refs.modules + $n.refs.tasks + $n.refs.docs + $n.refs.hosts) | join(" ") | gsub("_"; " "))
      ];
      # The body is the weakest signal, so a false positive there costs nothing:
      # it is searched as one case-insensitive substring, and `test(..;"i")` is
      # the same answer as downcasing it first in a sixth of the time (31 ms
      # against 195 ms for 157 bodies, measured 2026-11-07).
      [2, 3, 2, 3] as $w
      | . as $d
      | ($q | toks) as $qt
      # Token sets are built only when the query has a separator token: the
      # same condition that decides which scorer a token gets.
      | ($qt | map(select(sep(.)))) as $compound
      | [ .notes | to_entries[]
          | .key as $id | .value as $n
          | fields($id; $n) as $f
          | (if ($compound | length) > 0 then [$f[] | toks] else [] end) as $sets
          | $n.body as $body
          | ([ $qt[] as $t | ($t | rx) as $r
               | ([ range(0; 4) as $i
                    | select(
                        if sep($t)
                        then any($sets[$i][]; near_tok($t; .))
                        else strong_hit($f[$i]; $t) end)
                    | $w[$i] ] + (if ($body | test($r; "i")) then [1] else [] end)) as $hits
               | select(($hits | length) > 0)
               | {t: $t, w: ($hits | max)} ]) as $m
          | select(($m | length) > 0)
          | { id: $id,
              matched: ($m | length),
              total: ($qt | length),
              score: ([$m[].w] | add),
              status: $n.status,
              kind: $n.kind,
              title: $n.title,
              summary: $n.summary,
              from: $d.lineage[$id].from,
              ancestors: $d.lineage[$id].ancestors,
              descendants: $d.lineage[$id].descendants,
              refs: ($n.refs.tasks + $n.refs.modules) }
        ]
      | sort_by([-.matched, -.score, ($srank[.status] // 9)])
      | .[:$limit]
    ' <<<"$data")"
    if [ "${FORMAT:-}" = "json" ]; then
      printf '%s\n' "$hits"
      exit 0
    fi
    if [ "${FORMAT:-}" = "line" ]; then
      printf 'mode=near hits=%s\n' "$(jq 'length' <<<"$hits")"
      exit 0
    fi
    if [ "$(jq 'length' <<<"$hits")" -eq 0 ]; then
      echo "no note matches that intent — try fewer words, or 'ops:notes:search' for a phrase"
      exit 0
    fi
    printf '%-28s %-11s %-10s %s\n' "ID" "STATUS" "KIND" "TITLE"
    # The second line is one pre-joined string, not four tab-separated columns:
    # `IFS=$'\t'` treats tab as whitespace, so an empty field collapses and every
    # column after it shifts. One string cannot shift.
    jq -r '
      .[]
      | [ .id, .status, .kind, .title,
          ( [ "match \(.matched)/\(.total)",
              (if (.from | length) > 0 then "from " + (.from | join(",")) else empty end),
              (if (.descendants | length) > 0 then "led to " + (.descendants | join(",")) else empty end),
              (if (.refs | length) > 0 then "refs " + (.refs | join(", ")) else empty end) ]
            | map(select(. != "")) | join("  ·  ") ) ]
      | @tsv
    ' <<<"$hits" | while IFS=$'\t' read -r id status kind title second; do
      printf '%-28s %-11s %-10s %s\n' "$id" "$status" "$kind" "$title"
      printf '    %s\n' "$second"
    done
    ;;
  lineage)
    id="${1:-}"
    [ -n "$id" ] || { echo "usage: notes.sh lineage ID=<note>" >&2; exit 2; }
    if ! jq -e --arg id "$id" '.notes[$id] != null' <<<"$data" >/dev/null; then
      echo "notes: no note '$id' (near matches:)" >&2
      jq -r --arg id "$id" '.notes | keys[] | select(test($id; "i"))' <<<"$data" | head -8 >&2
      exit 1
    fi
    if [ "${FORMAT:-}" = "json" ]; then
      jq --arg id "$id" '.lineage[$id]' <<<"$data"
      exit 0
    fi
    if [ "${FORMAT:-}" = "line" ]; then
      jq -r --arg id "$id" '.lineage[$id] | "mode=lineage id=\($id) from=\(.from | length) supersedes=\(.supersedes | length) replacedBy=\(.replacedBy | length) descendants=\(.descendants | length) ancestors=\(.ancestors | length)"' <<<"$data"
      exit 0
    fi
    jq -r --arg id "$id" '
      . as $d | .notes[$id] as $n | .lineage[$id] as $l
      | "\($n.title)",
        "\($n.status) · \($n.kind)\(if $n.date then " · \($n.date)" else "" end)",
        "",
        (if ($l.from | length) > 0
         then "from:        " + ([$l.from[] | . + " (" + ($d.notes[.].status) + ")"] | join(", "))
         else empty end),
        (if ($l.supersedes | length) > 0
         then "supersedes:  " + ([$l.supersedes[] | . + " (" + ($d.notes[.].status) + ")"] | join(", "))
         else empty end),
        (if ($l.replacedBy | length) > 0
         then "replaced by: " + ([$l.replacedBy[] | . + " (" + ($d.notes[.].status) + ")"] | join(", "))
         else empty end),
        (if ($l.ancestors | length) > 0 then "ancestry:    \($l.ancestors | join(" <- "))" else empty end),
        # A superseding note is a descendant too, but it already printed on the
        # `replaced by` line; the pair would read as two successors.
        (($l.descendants - $l.replacedBy) | if length > 0
         then "led to:      " + ([.[] | . + " (" + ($d.notes[.].status) + ")"] | join(", "))
         else "led to:      nothing yet — a frontier note: attach a new idea with `from`" end),
        "",
        "summary: \($n.summary)"
    ' <<<"$data"
    ;;
  claims)
    open="$open_ids"
    if [ "${FORMAT:-}" = "json" ]; then
      jq --argjson open "$open" '{total: .counts.total, open: .counts.open, byClaim: .counts.byClaim, openByClaim: ([.notes[] | select(.status as $s | $open | index($s) != null)] | group_by(.claim) | map({key: (.[0].claim // "-"), value: length}) | from_entries), status: .counts.byStatus, evidence: ([.notes[] | .evidence] | group_by(.) | map({tier: .[0], notes: length}))}' <<<"$data"
      exit 0
    fi
    if [ "${FORMAT:-}" = "line" ]; then
      jq -r '"mode=claims notes=\(.counts.total) open=\(.counts.open) kinds=\(.counts.byClaim | length) evidence=\([.notes[] | .evidence] | group_by(.) | map("\(.[0]):\(length)") | join(","))"' <<<"$data"
      exit 0
    fi
    printf '%-19s %6s %6s  %s\n' "CLAIM" "NOTES" "OPEN" "EVIDENCE"
    jq -r --argjson open "$open" '
      [.notes[] | {claim: (.claim // "-"), evidence: .evidence, live: (.status as $s | $open | index($s) != null)}]
      | group_by(.claim)
      | map({claim: .[0].claim, notes: length, open: ([.[] | select(.live)] | length), evidence: ([.[].evidence] | unique | join(","))})
      | sort_by(-.notes)
      | .[] | [.claim, .notes, .open, .evidence] | @tsv
    ' <<<"$data" | while IFS=$'\t' read -r claim n o ev; do
      printf '%-19s %6s %6s  %s\n' "$claim" "$n" "$o" "$ev"
    done
    jq -r '"", "\(.counts.total) notes (\(.counts.open) open), each classified by flake/epistemics.nix noteClaims"' <<<"$data"
    ;;
  host)
    host="${1:-}"
    [ -n "$host" ] || { echo "usage: notes.sh host HOST=<host>" >&2; exit 2; }
    print_ids "$(jq -c --arg h "$host" '.byHost[$h] // []' <<<"$data")"
    ;;
  module)
    path="${1:-}"
    [ -n "$path" ] || { echo "usage: notes.sh module PATH=<repo-relative path>" >&2; exit 2; }
    print_ids "$(jq -c --arg p "$path" '.byModule[$p] // []' <<<"$data")"
    ;;
  task)
    name="${1:-}"
    [ -n "$name" ] || { echo "usage: notes.sh task TASK=<task name>" >&2; exit 2; }
    print_ids "$(jq -c --arg t "$name" '.byTask[$t] // []' <<<"$data")"
    ;;
  doc)
    path="${1:-}"
    [ -n "$path" ] || { echo "usage: notes.sh doc DOC=<repo-relative path>" >&2; exit 2; }
    print_ids "$(jq -c --arg p "$path" '.byDoc[$p] // []' <<<"$data")"
    ;;
  search)
    q="${1:-}"
    [ -n "$q" ] || { echo "usage: notes.sh search Q=<text>" >&2; exit 2; }
    list="$(jq -c --arg q "$q" '
      [.notes | to_entries[]
       | select((.key + " " + .value.title + " " + .value.summary + " " + .value.body)
                | ascii_downcase | contains($q | ascii_downcase))
       | .key]
    ' <<<"$data")"
    print_ids "$list"
    ;;
  *)
    echo "notes: unknown mode '$MODE' (list|claims|show|near|lineage|host|module|task|doc|search)" >&2
    exit 2
    ;;
esac
