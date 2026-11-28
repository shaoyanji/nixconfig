#!/usr/bin/env bash
# Regression fixture for `task checks:site:path` — the gate must fail on a vhost
# that still answers with a generation this tree did not build.
#
# The drift is real and was seen live: on 2026-11-28 `checks:site:path` failed
# against origin/main because delphi's vhost was still serving the previous
# `delphi-site` generation after the tree had moved. A deploy that finishes and
# leaves the old store path serving is the failure — 200 on every path, no error
# anywhere, and the only evidence is the path in the header.
#
# Cases: a previous generation (a real `*-delphi-site` store path from this
# machine, not a made-up string) exits 1 naming served and tree; this tree's own
# outPath exits 0; a response with no header at all exits 2.
#
# The gate reads `.#sites.delphi-site`, which exists only for aarch64, so on a
# host that cannot evaluate it this fixture exits 2 — the same "cannot tell" the
# gate reports, never a pass.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/site-drift.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

current="$(cd "$repo" && nix eval --raw .#sites.delphi-site.outPath 2>/dev/null)"
case "$current" in
  /nix/store/*-delphi-site) : ;;
  *)
    echo "fixture: .#sites.delphi-site does not evaluate here (aarch64 only) — cannot tell" >&2
    exit 2
    ;;
esac

# A real previous generation: newest store path that is not what this tree builds.
stale="$(ls -1dt /nix/store/*-delphi-site 2>/dev/null | grep -v -x -- "$current" | head -n 1)"
if [ -z "$stale" ] || [ ! -d "$stale" ]; then
  echo "fixture: no earlier delphi-site generation in the store to replay — cannot tell" >&2
  exit 2
fi

tmp="$(mktemp -d)"
server_pid=""
cleanup() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

fail=0
report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -6
  fail=1
}

start() { # $1 = header value, or "-" for no header
  port_file="$tmp/port.$RANDOM$RANDOM"
  python3 "$here/server.py" "$1" >"$port_file" 2>"$port_file.err" &
  server_pid=$!
  port=""
  for _ in $(seq 100); do
    [ -s "$port_file" ] && port="$(head -n 1 "$port_file")" && break
    kill -0 "$server_pid" 2>/dev/null || break
    sleep 0.1
  done
  [ -n "$port" ] || {
    echo "fixture: the stand-in printed no port" >&2
    cat "$port_file.err" >&2 2>/dev/null
    exit 2
  }
}

stop() {
  [ -n "$server_pid" ] || return 0
  kill "$server_pid" 2>/dev/null
  wait "$server_pid" 2>/dev/null
  server_pid=""
}

run_gate() {
  ATTR=sites.delphi-site URL="http://127.0.0.1:$port" TIMEOUT=10 \
    bash "$gate" 2>&1
}

# Case 1 — the previous generation, which is the drift this gate exists for.
start "$stale"
out="$(run_gate)"
rc=$?
stop
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'STALE' &&
  printf '%s' "$out" | grep -q -- "$stale" && printf '%s' "$out" | grep -q -- "$current"; then
  echo "ok   previous generation refused, both paths named, exit 1"
else
  report "stale generation: rc=$rc — expected exit 1 naming $stale against $current" "$out"
fi

# Case 2 — this tree's own build.
start "$current"
out="$(run_gate)"
rc=$?
stop
if [ "$rc" -eq 0 ]; then
  echo "ok   this tree's outPath accepted, exit 0"
else
  report "current generation: rc=$rc — expected exit 0" "$out"
fi

# Case 3 — a generation that predates the header.
start "-"
out="$(run_gate)"
rc=$?
stop
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'X-Site-Path'; then
  echo "ok   headerless answer cannot tell, exit 2"
else
  report "headerless: rc=$rc — expected exit 2 naming the header" "$out"
fi

exit "$fail"
