#!/usr/bin/env bash
# checks:repo:agents-ceiling — AGENTS.nix answers to its own byte budget, and
# the budget had no gate.
#
# Why (2026-11-28): `scripts/task/repo-blobs.sh` holds AGENTS.nix to a
# shrink-only ceiling below MAX, because the notes file is the one text blob that
# grows by design — at 531 KiB it tripped the 512 KiB threshold and the per-path
# ALLOW then admitted the blob permanently. That ceiling is consulted by
# `--index` and `--push` only: `--index` reads what is staged, and
# `checks:repo:blobs` runs `--history`, which skips AGENTS.nix on purpose
# (history is the record, not drift). So a note edit could land over budget with
# every gate green — measured the same day: a 521,054-byte AGENTS.nix passed the
# whole quick sweep and `repo-blobs --history` without a word, and the ceiling
# spoke only when the file was staged.
#
# This is the missing half: the file as it sits in the tree, against the number
# repo-blobs.sh holds it to, so an edit over budget is red before the commit
# rather than at a push `--no-verify` skips.
#
# The ceiling is read out of repo-blobs.sh, never copied, so the two cannot
# drift; a tree that lost the line is cannot-tell (exit 2), not a silent pass.
# `AGENTS_CEILING=` overrides it, which is how the fixture moves the line
# without editing the holder.
#
# Usage: agents-ceiling-check.sh [ROOT]   (ROOT defaults to this checkout)
# Exit 0 = the file fits, 1 = over (the trim is printed), 2 = cannot evaluate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-${ROOT:-$(cd "$here/../.." && pwd)}}"
root="${root%/}"

notes="$root/AGENTS.nix"
holder="$root/scripts/task/repo-blobs.sh"

[ -f "$notes" ] || {
  echo "agents-ceiling: no AGENTS.nix under $root — nothing to measure" >&2
  exit 2
}
[ -f "$holder" ] || {
  echo "agents-ceiling: no scripts/task/repo-blobs.sh under $root — it holds the ceiling" >&2
  exit 2
}

ceiling=""
if [ -n "${AGENTS_CEILING:-}" ]; then
  ceiling="$AGENTS_CEILING"
else
  ceiling="$(sed -n 's/^AGENTS_CEILING="\${AGENTS_CEILING:-\([0-9][0-9]*\)}".*/\1/p' "$holder" | head -n 1)"
fi
case "$ceiling" in
  '' | *[!0-9]*)
    echo "agents-ceiling: repo-blobs.sh declares no numeric AGENTS_CEILING — cannot tell" >&2
    exit 2
    ;;
esac

size="$(wc -c <"$notes" | tr -d '[:space:]')"

if [ "$size" -gt "$ceiling" ]; then
  printf 'OVER  %-16s AGENTS.nix is %s bytes, ceiling %s (trim %s)\n' \
    "agents-ceiling" "$size" "$ceiling" "$((size - ceiling))"
  cat <<'HINT'

The ceiling is shrink-only: a trim lowers it in the commit that frees the bytes,
nothing raises it. Move the passages that carry weight into docs/ or a skill and
leave the note a pointer, or cut what the note already says twice.

HINT
  exit 1
fi

printf 'ok     agents ceiling: AGENTS.nix %s bytes, ceiling %s (%s to spare)\n' \
  "$size" "$ceiling" "$((ceiling - size))"
exit 0
