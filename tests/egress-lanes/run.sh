#!/usr/bin/env bash
# Regression fixture for `task checks:egress:lanes` — the gate must fail on a
# lane that is declared and not serving, and must not blame the lane when the
# host itself has no route.
#
# The drift is real: f18b19fe probed both proxies on 2026-11-28 and both refused
# (frieren:8471 in 13 ms, lumi:8470 in 518 ms) while every config file in the
# tree was correct. `checks:egress:route` reads those files and stays green.
#
# Cases: a closed lane port fails naming that lane while the other answers; both
# answering proxies pass; an unreachable probe URL exits 2 instead of naming two
# dead lanes; a tree with no inventory cannot tell.
#
# Everything is loopback: no eval, no tailnet, no request leaves this host.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/egress-lanes-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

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
  printf '%s\n' "$2" | tail -8
  fail=1
}

# A port nothing listens on: bind :0, take the number, let it go. A hardcoded
# port would eventually be something else's.
closed_port() {
  python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

start_lane() {
  local out="$tmp/port.$RANDOM$RANDOM"
  python3 "$here/server.py" >"$out" 2>"$out.err" &
  server_pid=$!
  port=""
  for _ in $(seq 100); do
    [ -s "$out" ] && port="$(head -n 1 "$out")" && break
    kill -0 "$server_pid" 2>/dev/null || break
    sleep 0.1
  done
  [ -n "$port" ] || {
    echo "fixture: the lane stand-in printed no port" >&2
    cat "$out.err" >&2 2>/dev/null
    exit 2
  }
}

stop_lane() {
  [ -n "$server_pid" ] || return 0
  kill "$server_pid" 2>/dev/null
  wait "$server_pid" 2>/dev/null
  server_pid=""
}

# Case 1 — the drift: one proxy refuses while the host plainly has route.
start_lane
good="http://127.0.0.1:$port"
dead="http://127.0.0.1:$(closed_port)"
out="$(US_PROXY="$dead" LOCAL_PROXY="$good" PROBE_URL="$good/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_lane
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'OVER us' &&
  ! printf '%s' "$out" | grep -q 'OVER local'; then
  echo "ok   closed us lane refused, local lane still counted as serving, exit 1"
else
  report "refusing lane: rc=$rc — expected exit 1 naming us and not local" "$out"
fi

# Case 2 — both lanes serve.
start_lane
good="http://127.0.0.1:$port"
out="$(US_PROXY="$good" LOCAL_PROXY="$good" PROBE_URL="$good/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_lane
if [ "$rc" -eq 0 ]; then
  echo "ok   both lanes answered, exit 0"
else
  report "serving lanes: rc=$rc — expected exit 0" "$out"
fi

# Case 3 — no route from this host: cannot tell, and no lane is named.
start_lane
good="http://127.0.0.1:$port"
unreachable="http://127.0.0.1:$(closed_port)/"
out="$(US_PROXY="$good" LOCAL_PROXY="$good" PROBE_URL="$unreachable" TIMEOUT=3 bash "$gate" 2>&1)"
rc=$?
stop_lane
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'cannot tell' &&
  ! printf '%s' "$out" | grep -q 'OVER '; then
  echo "ok   dead control exits 2 without blaming a lane"
else
  report "no-route control: rc=$rc — expected exit 2 and no OVER line" "$out"
fi

# Case 4 — nothing to read.
mkdir -p "$tmp/empty"
out="$(ROOT="$tmp/empty" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "ok   tree without inventory cannot tell, exit 2"
else
  report "no inventory: rc=$rc — expected exit 2" "$out"
fi

exit "$fail"
