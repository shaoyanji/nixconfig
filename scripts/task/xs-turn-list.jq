# Render xs turns for `task agents:xs:list`.
#
# Input: the shim's {"count","scanned","truncated","events":[...]}. Subject is what
# resumability is keyed on, so liveness is decided per subject by its NEWEST entry:
# an older `in_progress` that a later `done` superseded is closed, not a live claim.
#
# Unresolved is not only in_progress. `blocked` is work whose next step cannot
# start and `failed` is a run that needs a second attempt, so a rule that counts
# only in_progress renders both as closed work and the operator's queue becomes
# invisible at exactly the moment an agent reads the log before starting. Neither
# word covers a preference: work that continues asynchronously is in_progress.
#
# Two further rules this file owns, so they exist once:
#   * fresh vs stale — an unresolved entry whose newest appearance is older than
#     $cutoff is abandoned until someone says otherwise. It is still printed, but
#     it does not fail the exit: a crashed agent's claim otherwise reds the gate
#     forever and teaches every later agent to ignore it.
#   * the last line is machine-only (`status<TAB>live|clear`); the script drops it
#     from the display and turns it into the exit code.
def trim: gsub("^\\s+|\\s+$"; "");
def kind: (.outcome // "") | sub("\\s.*$"; "") | sub(":$"; "");
def verb:
  (kind) as $k
  | if $k == "blocked" then "is blocked on"
    elif $k == "failed" then "failed in"
    else "is in_progress on" end;
def advice:
  (kind) as $k
  | if $k == "blocked" then "waiting on a decision; read the note before starting"
    elif $k == "failed" then "failed and unresolved; read the note before retrying"
    else "stop and report the collision" end;
def areas: [$claim | splits(",") | trim | select(length > 0)];
def newest:
  reduce .[] as $e ({};
    if has($e.subject) then . else . + {($e.subject): $e} end);
def clips($n): if length > $n then .[0:$n] + "…" else . end;
# RFC 3339 UTC sorts lexicographically; an offset timestamp is off by its offset,
# which is hours against a day-scale cutoff and never flips a real answer.
def fresh: (.ts[0:19] >= ($cutoff[0:19]));
# Either direction contains the other, so CLAIM=taskfiles/ matches a claim on
# taskfiles/agents.yml and a claim on `scripts/task` matches CLAIM=scripts/task/x.
def holds($p; $q): ($p | contains($q)) or ($q | contains($p));
# A turn's area is what it claimed and what it edited; the file list is the
# evidence, and a lane that claimed hosts/lumi and committed AGENTS.nix holds
# AGENTS.nix whatever its claim says.
def area($e): [($e.claims // [])[]?] + [($e.files_changed // [])[]?];
def overlap($e; $a):
  area($e) as $cs
  | [$a[]? as $x | $cs[] | select(holds(.; $x))] | unique;
def clashes($e; $a): (overlap($e; $a) | length) > 0;

(.events // []) as $ev
| (.count // ($ev | length)) as $total
| ($ev | newest | [.[]] | map(select(kind as $k | $k == "in_progress" or $k == "blocked" or $k == "failed"))) as $open
| ($open | map(select(fresh))) as $live
| ($open | map(select(fresh | not))) as $stale
| areas as $a
| ($live | map(select(.subject == $subject))) as $same
| ($live | map(select(clashes(.; $a)))) as $clash
| (
    "turns \($ev[0:$display] | length) of \($total)"
      + (if $subject != "" then "  subject=\($subject)" else "" end)
      + (if $claim != "" then "  claim=\($claim)" else "" end)
      + "  scanned \(.scanned)"
      + (if (.truncated // false) then "  SCAN CAPPED — older turns were not examined" else "" end)
  ),
  (if $liveonly == "1" then empty else
    ($ev[0:$display][]
    | "\(.ts[0:16])  \(.outcome)  \(.source)  \(.subject)"
      + (if (.claims // []) != [] then "\n    claims: \(.claims | join(", "))" else "" end)
      + (if (.action // "") != "" then "\n    \(.action | clips(160))" else "" end))
  end),
  (if $ev == [] then "  (nothing matches — widen REPO or drop SUBJECT)" else empty end),
  "== live claims (newest entry per subject is in_progress, blocked or failed, inside \($staleDays) days)",
  (if $live == []
   then "  none"
   else ($live[] | "  \(.ts[0:16])  \(.subject)  \(.source)  \(kind)  \(if kind == "in_progress" then (.action | clips(80)) else (.outcome | clips(100)) end)")
   end),
  (if $stale == [] then empty else
    "== stale claims (unresolved with no entry for \($staleDays)+ days — abandoned until someone posts an update)",
    ($stale[] | "  \(.ts[0:16])  \(.subject)  \(.source)  \(kind)  \(.outcome | clips(100))")
  end),
  "== verdict",
  (if $same != []
   then ($same[] | "LIVE  \(.source) \(verb) \(.subject) — \(advice)")
   elif $clash != []
   then ($clash[] | "LIVE  \(.source) holds \(overlap(.; $a) | join(",")) on \(.subject) — overlaps your CLAIM")
   elif $stale != []
   then ($stale[] | "stale  \(.source) left \(.subject) \(kind) — if it is yours, post an update on that subject; do not edit in parallel")
   elif $live != []
   then "note  live claims exist above; pass SUBJECT= or CLAIM= to test your own work (not an error here)"
   else "clear  nothing live for what was asked"
   end),
  (if ($same != [] or $clash != []) then "status\tlive" else "status\tclear" end)
