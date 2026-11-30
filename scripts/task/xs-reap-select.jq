# Which unresolved xs lanes a finished order left behind.
#
# Input: the read model from scripts/task/xs-turn-query.jq, rendered by
# `scripts/task/xs-turn-list.sh FORMAT=json` (not LIVE=1: `.live` is computed
# either way, but LIVE=1 narrows `.turns` to unresolved rows and the evidence
# this file looks for — the owner's later `done` — would be missing).
# Args: $now and $cutoff (both minute-precision UTC), $kinds (comma-separated
# outcomes to consider).
#
# A lane may only be closed by someone other than its owner when two facts hold:
#
#   1. no entry on that subject for longer than the cutoff, and
#   2. its owner has posted something newer on a different subject.
#
# The second fact is what separates abandoned from crashed. A steward that dies
# mid-turn goes silent, so nothing here may claim its lane: that claim stays
# live until STALE_DAYS (7) and only the owner or the operator can close it.
# A steward that finished the order and moved on leaves a newer turn behind, and
# its old subject will never be updated again — that is what this file selects.
#
# The rule is age plus supersession, never a keyword guess: a lane whose subject
# looks like a rebase/gate/push order is reaped because its owner demonstrably
# stopped working on it, not because the words in the order repeat.
#
# The evidence is the owner's newest CLOSED turn after the claim, falling back to
# its newest turn of any kind: "finished something else afterwards" is the fact
# that makes the old subject unfollowable, and a fresh claim alone is weaker.
def trim: gsub("^\\s+|\\s+$"; "");

(.["turns"] // []) as $all
# Collected into an array: `A as $x | body` runs body once per output of A, so a
# bare splits() here would emit one whole selection per outcome asked for.
| [$kinds | splits(",") | trim | select(length > 0)] as $wanted
| [
    (.["live"] // [])[]
    | select(.kind != null and (.kind as $k | $wanted | index($k)))
    | select(.ts[0:16] <= ($cutoff[0:16]))
    | . as $e
    | ([$all[] | select(.src == $e.src and .ts > $e.ts)] | sort_by(.ts)) as $later
    | select(($later | length) > 0)
    | (([$later[] | select(.out == "done")] | sort_by(.ts) | last) // ($later | last)) as $ev
    | {
        ts: $e.ts,
        subj: $e.subj,
        src: $e.src,
        kind: $e.kind,
        text: $e.text,
        # Whole minutes, floored: an age is evidence, not a duration promise.
        age_min: (((($now + ":00Z") | fromdateiso8601) - (($e.ts + ":00Z") | fromdateiso8601)) / 60 | floor),
        evidence_ts: $ev.ts,
        evidence_subj: $ev.subj
      }
  ]
| sort_by(-.age_min, .subj)
