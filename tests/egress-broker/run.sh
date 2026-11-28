#!/usr/bin/env bash
# Regression fixture for `task checks:egress:broker` — the gate must fail when a
# lane leaves by an exit it was not asked for, when the door serves something
# other than the broker, and must say "cannot tell" rather than blame a lane
# when there is no door to ask.
#
# The drift is real: main.go's flag defaults carried `lumi.….ts.net:8470` and
# `frieren.….ts.net:8471`, the names bf17a3c6 shipped and f18b19fe found
# refusing on delphi (MagicDNS is off there), so a build that lost the Nix flags
# would have sent every lane out of delphi's datacenter address.
#
# Cases: a bulk fetch that reports `upstream_lane: us` with `fallback: true`
# fails; a healthy door passes; a door that serves healthz but not /v1/fetch
# fails naming the door; a door whose health is false fails; a closed port exits
# 2 without naming a lane; a tree with no inventory exits 2; and a main.go that
# bakes a lane default fails.
#
# Everything is loopback: no eval, no tailnet, no request leaves this host.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/egress-broker-check.sh"

[ -f "$gate" ] || {
  echo "fixture: no gate at $gate" >&2
  exit 2
}

tmp="$(mktemp -d)"
door_pid=""
cleanup() {
  [ -n "$door_pid" ] && kill "$door_pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

fail=0
report() {
  echo "FAIL $1"
  printf '%s\n' "$2" | tail -10
  fail=1
}

closed_port() {
  python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

start_door() {
  local mode=$1 out="$tmp/port.$RANDOM$RANDOM"
  MODE="$mode" python3 "$here/stub.py" >"$out" 2>"$out.err" &
  door_pid=$!
  port=""
  for _ in $(seq 100); do
    [ -s "$out" ] && port="$(head -n 1 "$out")" && break
    kill -0 "$door_pid" 2>/dev/null || break
    sleep 0.1
  done
  [ -n "$port" ] || {
    echo "fixture: the door stand-in printed no port" >&2
    cat "$out.err" >&2 2>/dev/null
    exit 2
  }
  broker="http://127.0.0.1:$port"
}

stop_door() {
  [ -n "$door_pid" ] || return 0
  kill "$door_pid" 2>/dev/null
  wait "$door_pid" 2>/dev/null
  door_pid=""
}

# Case 1 — the drift: bulk came back out of another exit.
start_door fallback
out="$(BROKER_URL="$broker" PROBE_URL="$broker/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_door
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'OVER  lane-exit' &&
  printf '%s' "$out" | grep -q 'OVER  lane-fallback'; then
  echo "ok   a bulk fetch that left by us fails as lane-exit and lane-fallback"
else
  report "fallback bulk: rc=$rc — expected exit 1 naming lane-exit and lane-fallback" "$out"
fi

# Case 2 — the lane arrives.
start_door ok
out="$(BROKER_URL="$broker" PROBE_URL="$broker/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_door
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'bulk lane reached'; then
  echo "ok   a bulk lane that arrives passes, exit 0"
else
  report "healthy door: rc=$rc — expected exit 0" "$out"
fi

# Case 3 — the mount points at something that is not the broker.
start_door no-fetch
out="$(BROKER_URL="$broker" PROBE_URL="$broker/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_door
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'OVER  lane-status'; then
  echo "ok   a door that serves healthz but not /v1/fetch fails naming the response"
else
  report "wrong service: rc=$rc — expected exit 1 naming lane-status" "$out"
fi

# Case 4 — the door answers, and reports itself unhealthy.
start_door bad-health
out="$(BROKER_URL="$broker" PROBE_URL="$broker/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_door
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'OVER  door'; then
  echo "ok   a door whose health is false fails naming the door"
else
  report "unhealthy door: rc=$rc — expected exit 1 naming door" "$out"
fi

# Case 5 — no door to ask: cannot tell, and no lane is blamed.
out="$(BROKER_URL="http://127.0.0.1:$(closed_port)" PROBE_URL="http://127.0.0.1:1/" TIMEOUT=3 bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'cannot tell' &&
  ! printf '%s' "$out" | grep -q 'OVER  lane-'; then
  echo "ok   a closed door exits 2 without blaming a lane"
else
  report "closed door: rc=$rc — expected exit 2 and no lane OVER line" "$out"
fi

# Case 6 — nothing to read.
mkdir -p "$tmp/empty"
out="$(BROKER_URL= ROOT="$tmp/empty" bash "$gate" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "ok   tree without inventory cannot tell, exit 2"
else
  report "no inventory: rc=$rc — expected exit 2" "$out"
fi

# Case 7 — a lane address compiled into the binary.
mkdir -p "$tmp/baked/modules/services/fetch-broker"
cat >"$tmp/baked/modules/services/fetch-broker/main.go" <<'GO'
package main

import "flag"

func main() {
	usProxy := flag.String("us-proxy", "http://lumi.cloudforest-kardashev.ts.net:8470", "US lane")
	localProxy := flag.String("local-proxy", "http://frieren.cloudforest-kardashev.ts.net:8471", "local lane")
	flag.Parse()
	_ = usProxy
	_ = localProxy
}
GO
start_door ok
out="$(ROOT="$tmp/baked" BROKER_URL="$broker" PROBE_URL="$broker/probe" TIMEOUT=5 bash "$gate" 2>&1)"
rc=$?
stop_door
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'OVER  lane-default'; then
  echo "ok   a baked-in lane default fails naming lane-default"
else
  report "baked default: rc=$rc — expected exit 1 naming lane-default" "$out"
fi

exit "$fail"
