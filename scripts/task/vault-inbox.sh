#!/usr/bin/env bash
# vault-inbox.sh — append a curated entry to the per-host daily vault inbox file.
#
# One file per host per day: <vault>/inbox/<host>/<YYYY-MM-DD>.md, created once
# with source/host/date/status/tags frontmatter and only appended after that, so
# a hand-curated entry is never overwritten. An unreachable vault (NFS down or a
# dangling symlink) fails before any write, exit 2.
#
# Task: dev:vault:inbox · VAULT_DIR=, HOST=, DATE=, SOURCE= override the defaults.
set -euo pipefail

TEXT="${1:-}"
if [ -z "${TEXT// /}" ]; then
  echo "vault-inbox: TEXT is required" >&2
  exit 2
fi

VAULT="${VAULT_DIR:-$HOME/vaults/personal}"
if [ ! -d "$VAULT" ] || [ ! -w "$VAULT" ]; then
  echo "vault-inbox: vault is not a reachable writable directory: $VAULT (NFS down or dangling link)" >&2
  exit 2
fi

host="${HOST:-$(uname -n)}"
host="${host%%.*}"
day="${DATE:-$(date +%F)}"
src="${SOURCE:-nixconfig}"
case "$host" in
'' | *[!A-Za-z0-9._-]*)
  echo "vault-inbox: bad host name: $host" >&2
  exit 2
  ;;
esac
case "$day" in
[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
*)
  echo "vault-inbox: DATE must be YYYY-MM-DD: $day" >&2
  exit 2
  ;;
esac

dir="$VAULT/inbox/$host"
mkdir -p "$dir" || {
  echo "vault-inbox: could not create $dir" >&2
  exit 2
}
[ -w "$dir" ] || {
  echo "vault-inbox: $dir is not writable" >&2
  exit 2
}

file="$dir/$day.md"
if [ ! -e "$file" ]; then
  if ! (set -C; printf -- '---\nsource: %s\nhost: %s\ndate: %s\nstatus: inbox\ntags: [inbox]\n---\n\n# %s — %s\n' \
    "$src" "$host" "$day" "$host" "$day" >"$file") 2>/dev/null; then
    [ -e "$file" ] || {
      echo "vault-inbox: could not create $file" >&2
      exit 2
    }
  fi
fi

ts="$(date -u +%H:%M:%SZ)"
if ! printf '\n## %s · %s\n\n%s\n' "$ts" "$src" "$TEXT" >>"$file"; then
  echo "vault-inbox: append to $file failed" >&2
  exit 1
fi

printf '%s\n' "$file"
