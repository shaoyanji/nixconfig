# The xs note body, rendered by `jq -n -f` from `task ops:notes:add`.
#
# This file is the note schema. The shim (modules/services/agent-turns/shim/validate.go)
# fixes the field set and rejects an unknown key, so a caller never assembles JSON
# by hand. Values arrive as `--arg` strings, so prose with quotes stays literal.
#
# Lists arrive comma- or newline-separated; blank entries disappear.
def tolist:
  [splits("[\n,]")] | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0));

def ornull: if length > 0 then . else null end;

{
  id: $id,
  ts: $ts,
  source: $source,
  kind: $kind,
  note: $note,
  title: $title,
  status: $status,
  priority: ($priority | ornull),
  date: ($date | ornull),
  summary: $summary,
  body: $body,
  refs: {
    hosts: ($hosts | tolist),
    modules: ($modules | tolist),
    tasks: ($tasks | tolist),
    docs: ($docs | tolist)
  },
  links: ($links | tolist),
  from: ($from | tolist),
  supersedes: ($supersedes | tolist)
}
