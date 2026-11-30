#!/usr/bin/env bash
# pins-refresh.sh — refresh the small pinned datasets, and nothing large.
#
# `lib/pins.toml` is the registry: one file per pin, the command that refreshes
# it, and the size it must stay under. The refresh runs here, outside Nix,
# because the sources are the tailnet shim and a gist: neither is reachable from
# a build sandbox, and a build that needs the network is not a build. What Nix
# reads is the committed file, so the tree stays pure and the data stays fresh at
# the moment it is pushed.
#
# A refresh that fails (no token, no $HOME resume, gist unreachable) is SKIPPED
# and named on stderr: a push must not fail because one source was unavailable,
# and a silent skip would be worse than a loud one.
#
# Staging is named-path only. A refresh that changes a file writes it in the
# worktree and names it, but moves the index only when the author already staged
# that path — or when `--commit` is the run's whole intent. A pin that drifted
# upstream therefore waits for a deliberate `git add` instead of riding into
# whichever commit happened to be in flight.
#
# Two kinds of entry. A `[[pin]]` is a file in the tree, refreshed by its `cmd`.
# A `[[hash]]` is a fetch with no file here — a gist a shell reads, the SSH key
# list — where the hash is the whole pin, so every run re-reads it.
#
# A `[[hash]]` line carries the value that is pinned and the commit that pinned
# it, so the report answers "what does the build read, and since when" without a
# second lookup.
#
# Usage
#   pins-refresh.sh            refresh, print what changed
#   pins-refresh.sh --check    exit 1 when a pin is stale, without writing
#   pins-refresh.sh --commit   refresh and commit the changed pins
#
# Env
#   PINS=   registry path (default lib/pins.toml)
#   PIN_TIMEOUT=  seconds per refresh (default 120)
#
# Task: agents:pins:refresh · called by .githooks/pre-push
set -uo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
PINS=${PINS:-$ROOT/lib/pins.toml}
TIMEOUT=${PIN_TIMEOUT:-120}
mode=${1:---refresh}

[ -f "$PINS" ] || { printf 'pins: no registry at %s\n' "$PINS" >&2; exit 2; }

command -v yq >/dev/null || { printf 'pins: yq is not on PATH\n' >&2; exit 2; }

rows=$(yq -p toml -o json '.pin' "$PINS" | jq -r '.[] | [.name, .path, .cmd, (.max_bytes|tostring), (.manual // false), (.hash_key // "")] | @tsv') || {
  printf 'pins: could not read %s\n' "$PINS" >&2
  exit 2
}

hash_rows=$(yq -p toml -o json '.hash // []' "$PINS" | jq -r '.[] | [.key, (.file // "modules/config/fetches.json")] | @tsv') || {
  printf 'pins: could not read the [[hash]] table in %s\n' "$PINS" >&2
  exit 2
}

changed=()
skipped=()
indexed=()

# Snapshot of the index once, before any refresh writes: `may_stage` answers
# "did the author name this path?" rather than "is it staged now".
STAGED_PATHS=""
if [ "$mode" != --check ]; then
  STAGED_PATHS=$(git -C "$ROOT" diff --cached --name-only 2>/dev/null | tr '\n' ' ')
fi
may_stage() { # path
  [ "$mode" = --commit ] && return 0
  case " $STAGED_PATHS " in
  *" $1 "*) return 0 ;;
  esac
  return 1
}

# The pin's current sha256 as Nix reads it, or empty.
hash_value() { # key file
  jq -r --arg k "$1" '.. | objects | select(.key == $k) | .sha256 // empty' "$ROOT/$2" 2>/dev/null | head -1
}

# When this exact hash entered the tree. `-S` matches the value itself, not the
# row, so reformatting the entry does not read as a change; a hash still in the
# working tree has no commit to name yet.
hash_age() { # file value
  local line
  line=$(git -C "$ROOT" log -1 --format='%h %cs' -S"$2" -- "$1" 2>/dev/null)
  printf '%.20s %s' "${2:-none}" "${line:-uncommitted}"
}

# A gist Nix fetches is bytes with no file here: its sha256 is the only thing
# telling the build which revision it reads, so a gist that was added without a
# `[[hash]]` row, or whose hash was written bare, is drift nothing would report
# until the build failed. This proves both from the tree alone, which is what
# lets `--check` stay offline.
check_hashes() {
  local rc=0 key url file value known reg
  known=$(printf '%s\n%s\n' "$(printf '%s\n' "$rows" | cut -f6)" "$(printf '%s\n' "$hash_rows" | cut -f1)")

  for reg in modules/config/fetches.json modules/config/authorized-keys.json; do
    [ -f "$ROOT/$reg" ] || continue
    while IFS=$'\t' read -r key url; do
      [ -n "$key" ] || continue
      case "$url" in
      *gist.githubusercontent.com*) : ;;
      *) continue ;;
      esac
      if ! grep -qxF -- "$key" <<<"$known" ; then
        printf 'UNHASHED %-18s %s\n' "$key" "$reg" >&2
        rc=1
      fi
    done < <(jq -r '.. | objects | select(has("url") and has("key")) | [.key, .url] | @tsv' "$ROOT/$reg" 2>/dev/null)
  done

  while IFS=$'\t' read -r key file; do
    [ -n "$key" ] || continue
    value=$(hash_value "$key" "$file")
    # Nix's base32: digits and lowercase minus e, o, t and u — 52 of them.
    if ! [[ "$value" =~ ^sha256:[0-9abcdfghijklmnpqrsvwxyz]{52}$ ]]; then
      printf 'BADHASH  %-18s %s (%s)\n' "$key" "$file" "${value:-none}" >&2
      rc=1
    fi
  done <<<"$hash_rows"

  return "$rc"
}

# Rewrite one entry's sha256 in a fetch registry and stage the file when its
# bytes changed. The comparison is the file against itself: a hash repaired back
# to the committed value is a rewrite, and comparing with HEAD would call it
# unchanged.
refresh_hash() { # name key file
  local name="$1" key="$2" file="$3" before after log
  before=$(sha256sum "$ROOT/$file" | cut -d' ' -f1)
  if log=$(bash "$ROOT/scripts/task/nix-hash-update.sh" "$ROOT/$file" "$key" 2>&1); then
    after=$(sha256sum "$ROOT/$file" | cut -d' ' -f1)
    if [ "$before" = "$after" ]; then
      printf 'HASH   %-12s %-20s unchanged  %s\n' "$name" "$key" "$(hash_age "$file" "$(hash_value "$key" "$file")")"
    else
      git -C "$ROOT" add -- "$file"
      indexed+=("$file")
      printf 'HASH   %-12s %-20s rewritten  %s\n' "$name" "$key" "$(hash_age "$file" "$(hash_value "$key" "$file")")"
      changed+=("$key")
    fi
  else
    printf 'HASH   %-12s %-20s could not be re-hashed: %s\n' "$name" "$key" "$(tail -1 <<<"$log")" >&2
  fi
}

while IFS=$'\t' read -r name path cmd max manual hash_key; do
  [ -n "$name" ] || continue
  file="$ROOT/$path"

  # A manual pin is refreshed by hand, never here: the pre-commit hook runs
  # this on every commit, and a mirror of a live ledger auto-refreshed that
  # often is churn on every commit and a conflict on every concurrent rebase.
  # --check still reports staleness — the cadence is manual, not the honesty.
  if [ "$manual" = true ] && [ "$mode" != --check ]; then
    printf 'MANUAL %-12s %s — refresh by hand: %s\n' "$name" "$path" "$cmd"
    continue
  fi

  if [ "$mode" = --check ]; then
    if [ -f "$file" ] && git -C "$ROOT" diff --quiet -- "$path" 2>/dev/null &&
      git -C "$ROOT" diff --cached --quiet -- "$path" 2>/dev/null; then
      continue
    fi
    printf 'STALE  %-12s %s\n' "$name" "$path"
    changed+=("$name")
    continue
  fi

  if ! (cd "$ROOT" && timeout "$TIMEOUT" bash -c "$cmd") >/tmp/pins-"$name".log 2>&1; then
    printf 'SKIP   %-12s %s\n' "$name" "$(tail -1 /tmp/pins-"$name".log 2>/dev/null)"
    skipped+=("$name")
    continue
  fi

  [ -f "$file" ] || { printf 'SKIP   %-12s %s missing after refresh\n' "$name" "$path"; skipped+=("$name"); continue; }
  size=$(wc -c <"$file")
  if [ "$size" -gt "$max" ]; then
    printf 'LARGE  %-12s %s bytes > %s: not a pin, leave it out of the tree\n' "$name" "$size" "$max" >&2
    skipped+=("$name")
    continue
  fi

  unstaged_pin=0
  if git -C "$ROOT" diff --quiet -- "$path" 2>/dev/null &&
    git -C "$ROOT" diff --cached --quiet -- "$path" 2>/dev/null; then
    printf 'FRESH  %-12s %s\n' "$name" "$path"
  elif may_stage "$path"; then
    git -C "$ROOT" add -- "$path"
    indexed+=("$path")
    printf 'PIN    %-12s %s (%s bytes)\n' "$name" "$path" "$size"
    changed+=("$name")
  else
    printf 'PIN    %-12s %s (%s bytes) — left unstaged: git add -- %s\n' "$name" "$path" "$size" "$path"
    changed+=("$name")
    unstaged_pin=1
  fi

  # The same source is often a Nix fetch as well, and Nix pins the bytes, not
  # the URL: a refreshed pin with a stale hash fails the build that reads it.
  # Both files travel in one commit, so this runs whether or not the pin itself
  # moved — FRESH only means this file matches HEAD, not that the hash does.
  if [ -n "$hash_key" ] && [ "$unstaged_pin" = 1 ]; then
    # The hash describes the bytes Nix fetches, so moving it while the pin it
    # describes sits unstaged would commit a pair that disagrees.
    printf 'HASH   %-12s %-20s held: the pin it describes is unstaged\n' "$name" "$hash_key"
  elif [ -n "$hash_key" ]; then
    refresh_hash "$name" "$hash_key" modules/config/fetches.json
  fi
done <<<"$rows"

# The fetches with no pinned file of their own: nothing to compare, so read the
# upstream hash and stage the registry when it moved. Skipped in --check, which
# stays offline and file-only because pre-push runs it.
if [ "$mode" != --check ]; then
  while IFS=$'\t' read -r key file; do
    [ -n "$key" ] || continue
    refresh_hash fetch "$key" "$file"
  done <<<"$hash_rows"
fi

if [ "$mode" = --check ]; then
  check_hashes || exit 1
  [ ${#changed[@]} -eq 0 ] || { printf 'pins: %d stale — task pins:refresh\n' "${#changed[@]}" >&2; exit 1; }
  # The same line the refresh prints, minus the network: what the tree pins and
  # when each hash got there, read from git rather than a snapshot file.
  while IFS=$'\t' read -r key file; do
    [ -n "$key" ] || continue
    printf 'HASH   %-12s %-20s pinned     %s\n' "fetch" "$key" "$(hash_age "$file" "$(hash_value "$key" "$file")")"
  done <<<"$hash_rows"
  printf 'pins: all fresh (%d hashes)\n' "$(printf '%s\n' "$hash_rows" | cut -f1 | wc -l)"
  exit 0
fi

if [ ${#changed[@]} -eq 0 ]; then
  printf 'pins: nothing to refresh (%d skipped)\n' "${#skipped[@]}"
  exit 0
fi

if [ "$mode" = --commit ]; then
  # Only the pin paths: this mode names them, so the author's other staged work
  # stays out of a commit it does not describe.
  [ ${#indexed[@]} -gt 0 ] || { printf 'pins: nothing staged to commit\n' >&2; exit 1; }
  git -C "$ROOT" commit -m "pins: refresh ${changed[*]}" -- "${indexed[@]}" >/tmp/pins-commit.log 2>&1 &&
    printf 'pins: committed %s\n' "${changed[*]}" ||
    { printf 'pins: commit failed, see /tmp/pins-commit.log\n' >&2; exit 1; }
fi

printf 'pins: %d refreshed, %d skipped\n' "${#changed[@]}" "${#skipped[@]}"
