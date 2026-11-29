#!/usr/bin/env bash
# Legacy per-command agent-browser adapter for InstaBox clanker: the same argv
# a local run would take, the machine's stdout and exit status back. New work
# should use `task clanker:browser`, which runs a whole session script through
# the pinned numtide package in the overlay container. This adapter contains
# compatibility sessions under /data/tmp instead: browser state never lands in
# clanker's tmpfs or home directory, and `close` removes the session directory.
# Quoting is still the whole job — the eval script has spaces and quotes, and
# `instabox.sh exec` joins its arguments, so each one is double-quoted here
# (backslash-escaped argv splitting fails on clanker's side: the `\(` form
# arrives as a syntax error).
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

print_command=false
print_remote_command=false
if [ "${1:-}" = "--print-command" ]; then
  print_command=true
  shift
elif [ "${1:-}" = "--print-remote-command" ]; then
  print_remote_command=true
  shift
fi
[ $# -gt 0 ] || { printf 'usage: clanker-browser.sh [--print-command|--print-remote-command] <agent-browser args...>\n' >&2; exit 2; }

quote() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//\$/\\\$}
  s=${s//\`/\\\`}
  printf '"%s"' "$s"
}

session=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "--session" ]; then
    session="$arg"
  fi
  case "$arg" in
    --session=*) session="${arg#--session=}" ;;
  esac
  prev="$arg"
done
[ -n "$session" ] || session="${CLANKER_BROWSER_SESSION:-${AGENT_BROWSER_SESSION:-}}"
if [ -z "$session" ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    hash=$(printf '%s' "$PWD" | sha256sum | awk '{print $1}' | cut -c1-12)
  else
    hash=$(printf '%s' "$PWD" | cksum | awk '{print $1}')
  fi
  session="legacy-$hash"
fi
session=$(printf '%s' "$session" | tr -cd 'A-Za-z0-9._-')
[ -n "$session" ] || session='clanker-legacy'
runtime="/data/tmp/clanker-browser-$session"
runtimeq=$(quote "$runtime")
sessionq=$(quote "$session")

agent_cmd="agent-browser "
for arg in "$@"; do
  agent_cmd+="$(quote "$arg") "
done
agent_cmd=${agent_cmd% }

sweep='for d in /data/tmp/clanker-browser-*; do
  [ -d "$d" ] || continue
  [ "$d" = "$CLANKER_BROWSER_RUNTIME" ] && continue
  if [ ! -e "$d/keepalive" ] || [ -n "$(find "$d/keepalive" -mmin +75 2>/dev/null)" ]; then
    rm -rf "$d"
  fi
done'

reaper='if [ ! -s "$CLANKER_BROWSER_RUNTIME/reaper.pid" ] || ! kill -0 "$(cat "$CLANKER_BROWSER_RUNTIME/reaper.pid" 2>/dev/null)" 2>/dev/null; then
  (
    while [ -d "$CLANKER_BROWSER_RUNTIME" ]; do
      sleep 60
      if [ ! -e "$CLANKER_BROWSER_RUNTIME/keepalive" ] || [ -n "$(find "$CLANKER_BROWSER_RUNTIME/keepalive" -mmin +75 2>/dev/null)" ]; then
        rm -rf "$CLANKER_BROWSER_RUNTIME"
        break
      fi
    done
  ) >/dev/null 2>&1 &
  echo $! >"$CLANKER_BROWSER_RUNTIME/reaper.pid"
fi'

prefix="mkdir -p $runtimeq/home $runtimeq/tmp $runtimeq/cache $runtimeq/config; "
prefix+="export CLANKER_BROWSER_RUNTIME=$runtimeq; "
prefix+='touch "$CLANKER_BROWSER_RUNTIME/keepalive"; '
prefix+="$reaper; "
prefix+="$sweep; "
prefix+="export PATH=/data/home/.nix-profile/bin:\$PATH HOME=$runtimeq/home TMPDIR=$runtimeq/tmp XDG_CACHE_HOME=$runtimeq/cache XDG_CONFIG_HOME=$runtimeq/config AGENT_BROWSER_SESSION=$sessionq; "
cmd="$prefix$agent_cmd"

close_command=false
case "${1:-}" in
  close) close_command=true ;;
  --session) [ "${3:-}" = "close" ] && close_command=true ;;
  --session=*) [ "${2:-}" = "close" ] && close_command=true ;;
esac

if $close_command; then
  cmd="$cmd; rc=\$?; rm -rf $runtimeq; exit \$rc"
fi

if $print_command; then
  printf '%s\n' "$agent_cmd"
  exit 0
fi

if $print_remote_command; then
  printf '%s\n' "$cmd"
  exit 0
fi

exec bash "$here/instabox.sh" exec clanker "$cmd"
