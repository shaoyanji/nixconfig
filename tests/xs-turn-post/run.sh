#!/usr/bin/env bash
# Regression fixture for scripts/task/xs-turn-post.sh — the exit codes a caller
# trusts, not the prose it prints.
#
# The gap it closes: the shim's rejections were reachable in production with no
# fixture anywhere in tests/, so a caller that read only the exit code had
# nothing telling it whether "rejected" and "stored" differ. They must:
#   * 2 — the body never left the host (an oversize ACTION, bad input). Nothing
#     is sent, so nothing is queued;
#   * 5 — the shim answered and refused (400/401/405). The turn is not queued:
#     a 400 is poison in the replay, so requeueing it would block the queue;
#   * 4 — the endpoint did not answer. That is the one case where the body IS
#     queued, and the turn is not lost;
#   * 0 — stored (201/200).
#
# The shim is stubbed by a local HTTP server that serves whatever code the case
# asks for and records each body, so the fixture proves the classification
# without the tailnet, a token, or a real turn in the fleet log.
#
# Note the pipeline trap this fixture exists next to: `script | tail` reports the
# LAST command's status, so a rejection reads as 0 unless pipelinefail is set.
# Every case calls the script unwrapped for that reason.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/xs-turn-post.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "fixture: python3 is required" >&2; exit 2; }
command -v curl >/dev/null 2>&1 || { echo "fixture: curl is required" >&2; exit 2; }

fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
server_pid=
cleanup() {
  [ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

site="$work/site"
mkdir -p "$site"

cat >"$site/shim.py" <<'PY'
import json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

root = sys.argv[1]
code_file = os.path.join(root, "code")
log_file = os.path.join(root, "requests")

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n)
        with open(log_file, "ab") as fh:
            fh.write(body + b"\n")
        try:
            code = int(open(code_file).read().strip())
        except Exception:
            code = 500
        if code in (200, 201):
            payload = {"id": "03hc0fixtureturn0000000000",
                       "client_uuid": "3a433a81-55f0-44a5-a14b-5f467e660d79"}
        else:
            payload = {"error": "action is too long (fixture)"}
        out = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass

srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(os.path.join(root, "port"), "w") as fh:
    fh.write(str(srv.server_address[1]))
srv.serve_forever()
PY

python3 "$site/shim.py" "$site" &
server_pid=$!
port=
for _ in $(seq 1 150); do
  if [ -s "$site/port" ]; then port=$(cat "$site/port"); break; fi
  sleep 0.1
done
if [ -z "$port" ]; then
  echo "fixture: the stub shim never bound a port in 15 s" >&2
  exit 2
fi
token=$(printf 'x%.0s' $(seq 40))
url="http://127.0.0.1:$port"

# post <state-dir> <code> [VAR=val ...] — runs one post against a fresh state dir
# so queue.jsonl and last-turn.json never leak between cases.
post() {
  local state=$1 code=$2
  shift 2
  rm -rf "$state"
  mkdir -p "$state"
  : >"$site/requests"
  printf '%s' "$code" >"$site/code"
  env XDG_STATE_HOME="$state" XS_TURNS_URL="$url" AGENT_TURNS_TOKEN="$token" "$@" \
    bash "$script" >"$work/out" 2>"$work/err"
  return $?
}

queue_of() { # queue_of <state> — pending lines, 0 when absent
  local q="$1/agent-turns/queue.jsonl"
  [ -s "$q" ] || { printf '0'; return 0; }
  grep -c . "$q" || true
}

sent() { # sent — bodies the stub received
  [ -s "$site/requests" ] || { printf '0'; return 0; }
  grep -c . "$site/requests" || true
}

long=$(printf 'a%.0s' $(seq 565))

# --- 2: oversize body never leaves the host --------------------------------------
post "$work/s-oversize" 201 SUBJECT=nixconfig:fixture ACTION="$long" OUTCOME=done SOURCE=fixture
rc=$?
if [ "$rc" -eq 2 ]; then ok "an oversize ACTION exits 2"; else bad "oversize ACTION: rc=$rc want 2 — $(cat "$work/err")"; fi
if [ "$(sent)" -eq 0 ]; then ok "the oversize body was not sent"; else bad "the oversize body reached the shim"; fi
if [ "$(queue_of "$work/s-oversize")" -eq 0 ]; then ok "nothing was queued for bad input"; else bad "bad input was queued"; fi

# --- 5: the shim refuses ---------------------------------------------------------
post "$work/s-400" 400 SUBJECT=nixconfig:fixture "ACTION=a short turn" OUTCOME=done SOURCE=fixture
rc=$?
if [ "$rc" -eq 5 ]; then ok "a 400 rejection exits 5"; else bad "400: rc=$rc want 5 — $(cat "$work/err")"; fi
if grep -q 'http 400' "$work/err"; then ok "the rejection names the status"; else bad "no status on stderr: $(cat "$work/err")"; fi
if grep -q 'action is too long (fixture)' "$work/err"; then ok "the shim's reason reaches stderr"; else bad "the shim's reason was swallowed: $(cat "$work/err")"; fi
if [ "$(queue_of "$work/s-400")" -eq 0 ]; then ok "a refused turn is not queued"; else bad "a 400 was queued — replay poison"; fi

post "$work/s-401" 401 SUBJECT=nixconfig:fixture "ACTION=a short turn" OUTCOME=done SOURCE=fixture
rc=$?
if [ "$rc" -eq 5 ]; then ok "a 401 rejection exits 5"; else bad "401: rc=$rc want 5 — $(cat "$work/err")"; fi

# --- 201: stored ------------------------------------------------------------------
post "$work/s-201" 201 SUBJECT=nixconfig:fixture "ACTION=a short turn" OUTCOME=done SOURCE=fixture
rc=$?
if [ "$rc" -eq 0 ]; then ok "a stored turn exits 0"; else bad "201: rc=$rc want 0 — $(cat "$work/err")"; fi
if grep -q 'http      201' "$work/out"; then ok "the success line reports 201"; else bad "no http line: $(cat "$work/out")"; fi

# --- 4: no answer, body kept ------------------------------------------------------
# Port 1 on loopback answers nothing, and refuses immediately, so the case costs
# no timeout.
rm -rf "$work/s-dead"
mkdir -p "$work/s-dead"
env XDG_STATE_HOME="$work/s-dead" XS_TURNS_URL=http://127.0.0.1:1 AGENT_TURNS_TOKEN="$token" \
  SUBJECT=nixconfig:fixture "ACTION=a short turn" OUTCOME=done SOURCE=fixture \
  bash "$script" >"$work/out" 2>"$work/err"
rc=$?
if [ "$rc" -eq 4 ]; then ok "an unreachable endpoint exits 4"; else bad "dead endpoint: rc=$rc want 4 — $(cat "$work/err")"; fi
if [ "$(queue_of "$work/s-dead")" -eq 1 ]; then ok "the undelivered body is queued once"; else bad "queued $(queue_of "$work/s-dead") line(s), want 1"; fi
if grep -q 'queued' "$work/err"; then ok "stderr says the turn is queued"; else bad "queue not reported: $(cat "$work/err")"; fi

# --- a tree with no commits: an absent base, not a refusal ---------------------
# `rev-parse HEAD` prints the literal word `HEAD` and exits 128 on an unborn
# branch, and `$(… || true)` kept that word, so every post from such a tree died
# at exit 2 with "BASE_COMMIT must be a git hash: HEAD" (measured on vera
# 2026-12-03, a tree that is intent-to-add only). A post from one now succeeds
# and records a null base rather than the word HEAD.
unborn="$work/unborn"
mkdir -p "$unborn/scripts"
cp -a "$repo/scripts/." "$unborn/scripts/"
( cd "$unborn" && git init -q )
rm -rf "$work/s-unborn"
mkdir -p "$work/s-unborn"
: >"$site/requests"
printf '%s' 201 >"$site/code"
env XDG_STATE_HOME="$work/s-unborn" XS_TURNS_URL="$url" AGENT_TURNS_TOKEN="$token" \
  SUBJECT=fixture:unborn "ACTION=a turn from a tree with no commits" OUTCOME=done SOURCE=fixture \
  bash "$unborn/scripts/task/xs-turn-post.sh" >"$work/out" 2>"$work/err"
rc=$?
if [ "$rc" -eq 0 ]; then ok "an unborn tree posts instead of refusing"; else bad "unborn tree: rc=$rc want 0 — $(cat "$work/err")"; fi
if grep -q '"base_commit":null' "$site/requests"; then ok "an unborn tree records a null base_commit"; else bad "unborn base_commit: $(cat "$site/requests")"; fi

[ "$fail" -eq 0 ] && echo "xs-turn-post:test: all cases pass"
exit "$fail"
