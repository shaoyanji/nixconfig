#!/usr/bin/env bash
# Fixture for the apps:send deliverability gate (2026-12-04).
#
# `agents:apps:send` is the one step in the apps lane that leaves the host, and
# its two reads — a recipient the row or TO= names, and a transport answering a
# TCP connect inside 3 s — were proved by hand against the live archive. A proof
# by hand is a fact that expires: the row under it is edited, the himalaya config
# moves, and the gate keeps reporting the old answer. This fixture holds the two
# reads still and exercises them through the real task, the real apps-db.sh and a
# loopback archive, so a gate that refuses to send is a case rather than a claim.
#
# Cases, each one a way the gate can fail to gate:
#   1. a row with no address anywhere exits 2, names the recipient it is
#      missing, and transmits nothing — the archive is read, not skipped;
#   2. a named recipient with an endpoint that does not answer exits 2, says
#      which host:port stayed silent, and transmits nothing;
#   3. both reads agree — a listening socket and a TO= — and the gate opens,
#      then the send step's own hold refuses it, still transmitting nothing.
#      Without this the first two cases pass on a task that always exits 2.
#
# Nothing here can transmit: the only verb in the lane that sends is himalaya,
# and himalaya is a sentinel on PATH that records its own invocation. A case
# that finds that file has transmitted a message with no packet and no letter.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

for cmd in python3 curl jq task; do
  command -v "$cmd" >/dev/null || { echo "fixture: no $cmd" >&2; exit 2; }
done
[ -f "$repo/scripts/task/apps-db.sh" ] || { echo "fixture: no apps-db.sh" >&2; exit 2; }

fail=0
note() { if [ "$1" = ok ]; then echo "ok   $2"; else echo "FAIL $2"; fail=1; fi; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; [ -n "${server_pid:-}" ] && kill "$server_pid" 2>/dev/null; [ -n "${listen_pid:-}" ] && kill "$listen_pid" 2>/dev/null' EXIT

# The canned archive: two rows, because the two refusals read different fields.
# `acme-eng` carries no recruiterEmail and no date in its next action, which is
# the live shape of a row built from a scraped posting; `held-eng` carries a send
# date the lane will not reach on its own, which is case 3's own refusal. The
# server answers the two endpoints apps-db.sh reads — application-get and
# application-mail — and nothing else.
cat >"$tmp/mock.py" <<'PY'
import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

ROWS = [
    {
        "id": "acme-eng",
        "company": "Acme GmbH",
        "role": "Platform Engineer",
        "stage": "prep",
        "status": "prep",
        "nextAction": "Follow up after the interview — the panel replies by mail",
    },
    {
        "id": "held-eng",
        "company": "Held AG",
        "role": "Site Reliability Engineer",
        "stage": "prep",
        "status": "prep",
        "nextAction": "Send on approval, held to 2099-12-31",
    },
]


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/api/application-get"):
            query = self.path.split("?", 1)[-1]
            wanted = query.split("id=", 1)[-1].split("&", 1)[0]
            wanted = wanted.replace("%20", " ").replace("+", " ")
            body = json.dumps([r for r in ROWS if r["id"] == wanted]).encode()
        elif self.path.startswith("/api/application-mail"):
            body = b"[]"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), Handler)
with open("PORTFILE", "w") as handle:
    handle.write(str(server.server_address[1]))
threading.Thread(target=server.serve_forever, daemon=True).start()
threading.Event().wait()
PY

( cd "$tmp" && python3 mock.py ) &
server_pid=$!
for _ in $(seq 1 50); do [ -s "$tmp/PORTFILE" ] && break; sleep 0.1; done
[ -s "$tmp/PORTFILE" ] || { echo "fixture: the mock archive never came up" >&2; exit 2; }
api="http://127.0.0.1:$(cat "$tmp/PORTFILE")"

# The sentinel: any himalaya invocation proves a message left, because nothing
# else in the path under test can transmit. `--send` is passed by the gate unless
# DRY=1, so a gate that opened and a gate that never ran look identical from the
# output alone — this file is the difference.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/himalaya" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$tmp/SENT"
exit 0
SH
chmod +x "$tmp/bin/himalaya"

# The sentinel is evidence only if it can record. Prove it fires once here, so
# that every absence below reads as "himalaya never ran" rather than as "nothing
# was listening to himalaya" — a PATH the task does not pass down would make
# three green cases prove nothing at all.
PATH="$tmp/bin:$PATH" himalaya message send </dev/null >/dev/null 2>&1
if [ -s "$tmp/SENT" ]; then
  note ok "the sentinel records a himalaya call, so its absence is evidence"
else
  note fail "the sentinel records a himalaya call, so its absence is evidence"
fi
rm -f "$tmp/SENT"

# Every case runs the real task, so its exit status is the status the operator
# gets. HIMALAYA_CONFIG names a path that does not exist: the transport walk
# must never find a live account on the machine this fixture runs on.
# 1. no recipient anywhere — the archive is read and the row is the answer
APPFLOW_API="$api" HIMALAYA_CONFIG=/nonexistent/config.toml PATH="$tmp/bin:$PATH" \
  task -x agents:apps:send ID=acme-eng >"$tmp/out" 2>"$tmp/err"
rc=$?
if [ "$rc" -eq 2 ] && grep -q "names no recipient" "$tmp/err"; then
  note ok "a row with no address exits 2 and names the missing recipient"
else
  note fail "a row with no address exits 2 and names the missing recipient (rc $rc)"
fi
if [ -e "$tmp/SENT" ]; then
  note fail "the missing-recipient refusal transmits nothing"
  rm -f "$tmp/SENT"
else
  note ok "the missing-recipient refusal transmits nothing"
fi

# 2. a named recipient, an endpoint that answers nothing — port 1 has no listener
APPFLOW_API="$api" HIMALAYA_CONFIG=/nonexistent/config.toml TO=hr@example.com \
  APPFLOW_SMTP=127.0.0.1:1 PATH="$tmp/bin:$PATH" \
  task -x agents:apps:send ID=held-eng >"$tmp/out" 2>"$tmp/err"
rc=$?
if [ "$rc" -eq 2 ] && grep -q "transport unreachable" "$tmp/err" && grep -q "127.0.0.1:1" "$tmp/err"; then
  note ok "a silent endpoint exits 2 and names the host:port that stayed silent"
else
  note fail "a silent endpoint exits 2 and names the host:port that stayed silent (rc $rc)"
fi
if [ -e "$tmp/SENT" ]; then
  note fail "the silent-endpoint refusal transmits nothing"
  rm -f "$tmp/SENT"
else
  note ok "the silent-endpoint refusal transmits nothing"
fi

# 3. both reads agree, so the gate opens; the hold in the row refuses the send
#    step instead. This is the control: without it, a task that refuses to send
#    under every input would satisfy cases 1 and 2 and prove nothing.
cat >"$tmp/listen.py" <<'PY'
import socket
import threading

sock = socket.socket()
sock.bind(("127.0.0.1", 0))
sock.listen(4)
with open("PORTFILE", "w") as handle:
    handle.write(str(sock.getsockname()[1]))


def accept():
    while True:
        try:
            conn, _ = sock.accept()
            conn.close()
        except OSError:
            return


threading.Thread(target=accept, daemon=True).start()
threading.Event().wait()
PY
( cd "$tmp" && python3 listen.py ) &
listen_pid=$!
rm -f "$tmp/PORTFILE"
for _ in $(seq 1 50); do [ -s "$tmp/PORTFILE" ] && break; sleep 0.1; done
[ -s "$tmp/PORTFILE" ] || { echo "fixture: the listening socket never came up" >&2; exit 2; }
port="$(cat "$tmp/PORTFILE")"

APPFLOW_API="$api" HIMALAYA_CONFIG=/nonexistent/config.toml TO=hr@example.com \
  APPFLOW_SMTP="127.0.0.1:$port" DRY=1 PATH="$tmp/bin:$PATH" \
  task -x agents:apps:send ID=held-eng >"$tmp/out" 2>&1
rc=$?
if grep -q "transport 127.0.0.1:$port reachable" "$tmp/out" &&
   grep -q "held to 2099-12-31" "$tmp/out"; then
  note ok "a reachable endpoint opens the gate and the row's hold stops the send"
else
  note fail "a reachable endpoint opens the gate and the row's hold stops the send (rc $rc)"
fi
if [ -e "$tmp/SENT" ]; then
  note fail "the opened gate's hold transmits nothing"
  rm -f "$tmp/SENT"
else
  note ok "the opened gate's hold transmits nothing"
fi

if [ "$fail" -ne 0 ]; then
  echo "FAIL: the apps:send gate regressed" >&2
  exit 1
fi
echo "PASS: apps:send refuses a missing recipient and a silent endpoint, and still transmits nothing"
