#!/usr/bin/env bash
# ==============================================================================
# PUSH CALLERS — a push goes through the guard, or it is a named exception
# ==============================================================================
# push-guard.sh closes the window between a fetch and a send, but only for the
# callers that ask it. A caller running `git push` on its own keeps the false
# green available, and no fixture of the guard can see it: the bypass lives in a
# different file (measured 2026-11-29 — seven of them, all green gates).
#
# So the callers are enumerated. An occurrence is a non-comment line matching
# `git push` where a command can start — line start, `;`, `&`, `|`, `(`, or a
# YAML `- ` list marker — in scripts/task/*.sh (except the three files that own
# the push: git-push.sh, push-guard.sh, and this one) or in taskfiles/*.yml. A
# message string that merely says "git push failed" is prose, not a bypass.
#
# A file may keep its own `git push` when it wraps the guard around it: a
# non-comment mention of push-guard.sh plus a `--post` call in the same file is
# guarded inline, and [checks:push-guard] already fixtures those bytes. Anything
# else needs a row:
#
#   <path>	<count>	<why it still pushes directly>
#
# Three shapes fail, and they are different mistakes: an unguarded occurrence
# with no row (a new bypass), a count that no longer matches its row (a change
# nobody ratcheted), and a row whose occurrences are gone (stale permission).
# The list only shrinks — routing a caller means deleting its row in the same
# commit.
#
# The gate also proves its own detector. A list comparison that has only ever
# been run against a clean tree cannot tell "no bypass" from "a scan that reads
# nothing", so every run replays a real past tree: the sops helper as it stood
# before it was routed (`1c736336:scripts/task/sops-edit-commit.sh`), which
# pushed master directly with no guard mention. The replay must exit 1 and name
# the file; if it passes, the gate is decorative and fails instead of reporting
# green. `PUSH_CALLERS_FIXTURE_AT=<sha>:<path>` points the replay elsewhere (used
# to show the check has teeth), `PUSH_CALLERS_FIXTURE=0` skips it.
#
# EXIT 0 every direct push is named; 1 a bypass, a stale row, or a replay that
# does not refuse; 2 cannot tell.
# ==============================================================================
set -uo pipefail

repo="${PUSH_CALLERS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
cd "$repo" || exit 2
fixture="${PUSH_CALLERS_FIXTURE:-1}"
fixture_at="${PUSH_CALLERS_FIXTURE_AT:-1c736336:scripts/task/sops-edit-commit.sh}"
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

allow="${PUSH_CALLERS_ALLOWLIST:-$repo/modules/config/push-callers.tsv}"

if [ ! -d scripts/task ] || [ ! -d taskfiles ]; then
  echo "push callers: cannot tell — scripts/task or taskfiles is missing under $repo" >&2
  exit 2
fi
if [ ! -f "$allow" ]; then
  echo "push callers: cannot tell — no allowlist at $allow" >&2
  exit 2
fi

# path<TAB>line for every non-comment line that pushes.
hits="$(
  {
    for f in scripts/task/*.sh; do
      [ -e "$f" ] || continue
      case "$f" in
      scripts/task/git-push.sh | scripts/task/push-guard.sh | scripts/task/push-callers-check.sh) continue ;;
      esac
      awk -v F="$f" '!/^[[:space:]]*#/ && /(^|[;&|()])[[:space:]]*(-[[:space:]]+)?git push/ { print F "\t" FNR }' "$f"
    done
    for f in taskfiles/*.yml; do
      [ -e "$f" ] || continue
      awk -v F="$f" '!/^[[:space:]]*#/ && /(^|[;&|()])[[:space:]]*(-[[:space:]]+)?git push/ { print F "\t" FNR }' "$f"
    done
  } | sort
)"

found="$(printf '%s' "$hits" | awk -F'\t' 'NF { c[$1]++ } END { for (p in c) print p "\t" c[p] }' | sort)"
total="$(printf '%s' "$hits" | awk -F'\t' 'NF' | wc -l | tr -d ' ')"
files="$(printf '%s' "$found" | awk -F'\t' 'NF' | wc -l | tr -d ' ')"

fail=0
status=0

# The guard wrapped around this file's own push? A non-comment mention of it and
# a --post call, both present, is the shape the fixture already proves.
guarded_inline() {
  grep -vE '^[[:space:]]*#' "$1" | grep -q 'push-guard\.sh' || return 1
  grep -vE '^[[:space:]]*#' "$1" | grep -q -- '--post' || return 1
  return 0
}

# A row per file, or a failure per file.
while IFS=$'\t' read -r path n; do
  [ -n "$path" ] || continue
  if guarded_inline "$path"; then
    echo "ok   $path: $n direct push(es), guarded inline (pre and post)"
    continue
  fi
  row="$(awk -F'\t' -v P="$path" '$1 == P { print $2 "\t" $3; exit }' "$allow")"
  if [ -z "$row" ]; then
    echo "FAIL $path: $n direct push(es), no row in ${allow#"$repo"/}"
    awk -F'\t' -v P="$path" -v pad="    " '$1 == P { print pad "line " $2 }' <<<"$hits"
    fail=1
    continue
  fi
  want="${row%%$'\t'*}"
  if [ "$want" != "$n" ]; then
    echo "FAIL $path: $n direct push(es), the row says $want — ratchet it or route one"
    fail=1
    continue
  fi
  echo "ok   $path: $n direct push(es), as the row says"
done <<<"$found"

# A row whose occurrences are gone is permission nobody needs.
while IFS=$'\t' read -r path want why; do
  [ -n "${path:-}" ] || continue
  case "$path" in \#*) continue ;; esac
  if ! printf '%s' "$found" | awk -F'\t' -v P="$path" '$1 == P { f = 1 } END { exit !f }'; then
    echo "FAIL $path: the row is stale — no direct push left, delete it ($why)"
    fail=1
  fi
done <"$allow"

# The replay: a real past tree, a real bypass, and the refusal this gate owes.
replay() {
  local sha path tree out rc
  sha="${fixture_at%%:*}"
  path="${fixture_at#*:}"
  if ! git rev-parse --git-dir >/dev/null 2>&1; then
    echo "ok   the past-mistake replay needs a git checkout; not available here"
    return 0
  fi
  if ! git cat-file -e "$sha:$path" 2>/dev/null; then
    echo "FAIL the replay cannot read $sha:$path — the fixture points at nothing" >&2
    return 1
  fi
  tree="$(mktemp -d "${TMPDIR:-/tmp}/push-callers-XXXXXX")" || return 1
  mkdir -p "$tree/$(dirname "$path")" "$tree/scripts/task" "$tree/taskfiles" "$tree/modules/config"
  git show "$sha:$path" >"$tree/$path"
  : >"$tree/modules/config/push-callers.tsv"
  out="$(PUSH_CALLERS_ROOT="$tree" PUSH_CALLERS_ALLOWLIST="$tree/modules/config/push-callers.tsv" PUSH_CALLERS_FIXTURE=0 bash "$self" 2>&1)"
  rc=$?
  rm -rf "$tree"
  if [ "$rc" -ne 1 ]; then
    echo "FAIL the replay returned $rc on a past tree that pushed directly ($sha:$path) — expected 1" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi
  if ! printf '%s' "$out" | grep -q -- "$path"; then
    echo "FAIL the replay refused without naming $path" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi
  echo "ok   the past mistake is refused: $sha:$path pushed directly and is named"
  return 0
}

if [ "$fixture" = 1 ]; then
  replay || fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "push callers: $total direct push(es) in $files file(s); route one through scripts/task/git-push.sh or push-guard.sh and delete its row"
  exit 1
fi

if [ "$total" -eq 0 ]; then
  echo "push callers: every push in scripts/task and taskfiles goes through the guard"
else
  echo "push callers: $total direct push(es) in $files file(s), each guarded inline or named in ${allow#"$repo"/}"
fi
exit "$status"
