#!/usr/bin/env bash
# checks:notes — AGENTS.nix answers to the note schema in the sweep, not only as
# an unbuildable flake check.
#
# Why (2026-11-28): `lib/agents-notes.nix` validates every note and
# `checks.<system>.agents-notes-schema` throws on the first bad one, but nothing
# in `checks:quick` ever built that attribute — a sweep only spends eval, and a
# gate that needs `nix build` is not in it. The result was three live violations
# (`egress-architecture` and `lumi-autonomous-worker-plane` over the 30-line
# body cap, the lumi summary over 400 chars) with the whole quick sweep green
# and `.#agentsNotes.ok` false for anyone who asked. This runs the same
# validation the check does through `.#agentsNotes.issues`, which is a 0.3 s
# eval, and prints every issue instead of the first.
#
# The rules themselves stay in `lib/agents-notes.nix`: this script never restates
# a cap, so a changed limit reaches the gate by itself. A tree whose flake cannot
# eval, or that lost the attribute, is cannot-tell (exit 2), not a pass.
#
# Usage: agents-notes-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = schema clean, 1 = issues (each printed), 2 = cannot evaluate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

[ -f "$root/AGENTS.nix" ] || {
  echo "agents-notes: no AGENTS.nix under $root — nothing to validate" >&2
  exit 2
}
[ -f "$root/lib/agents-notes.nix" ] || {
  echo "agents-notes: no lib/agents-notes.nix under $root — it holds the schema" >&2
  exit 2
}

err="$(mktemp)"
trap 'rm -f "$err"' EXIT
cd "$root" || exit 2

# `.?submodules=1` is how the rest of the tree evals a dirty checkout; a bare
# `.#` refuses one, which would make this gate red for the wrong reason.
if ! raw="$(nix eval --json '.?submodules=1#agentsNotes.issues' 2>"$err")"; then
  echo "agents-notes: could not evaluate .#agentsNotes.issues — cannot tell" >&2
  tail -3 "$err" >&2
  exit 2
fi

case "$raw" in
  \[*)
    ;;
  *)
    echo "agents-notes: .#agentsNotes.issues is not a JSON list — cannot tell" >&2
    exit 2
    ;;
esac

count="$(printf '%s' "$raw" | jq 'length')"
if [ "$count" -eq 0 ]; then
  printf 'ok     agents notes: %s issue(s), every note inside the schema\n' "$count"
  exit 0
fi

printf '%s' "$raw" | jq -r '.[]' | while IFS= read -r issue; do
  printf 'BAD   %-16s %s\n' "agents-notes" "$issue"
done
cat <<'HINT'

The caps live in lib/agents-notes.nix: a traceable note is distilled (body <= 30
lines, summary <= 400 chars) and links the code it describes. Tens of lines mean
the note is a document — archive it under docs/ and leave the note a pointer, or
cut what it already says twice.
HINT
echo "agents-notes: $count note(s) outside the schema" >&2
exit 1
