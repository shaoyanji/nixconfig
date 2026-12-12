#!/usr/bin/env bash
# checks:notes — AGENTS.nix answers to the note schema in the sweep, not only as
# an unbuildable flake check.
#
# Nix owns the note schema. The task graph resolves refs.tasks, including
# aliases and wildcard tasks, without an import-from-derivation during eval.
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

if ! raw="$(nix eval --json '.?submodules=1#agentsNotes' \
  --apply 'notes: { inherit (notes) issues byTask; }' 2>"$err")"; then
  echo "agents-notes: could not evaluate the schema and task index" >&2
  tail -3 "$err" >&2
  exit 2
fi

python3 scripts/task/lib/taskfile_graph.py note-refs <<<"$raw" || exit $?
echo "ok     agents notes: 0 issues, schema and task references valid"
