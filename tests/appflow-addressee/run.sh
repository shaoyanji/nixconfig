#!/usr/bin/env bash
# Fixture for the addressee guard (2026-12-04).
#
# The Eficode packet shipped the fallback's Baseten letter through build, gate
# and review because nothing in the pipeline read the text. The guard scans
# the letter against every tracked company's core name and fails when one
# other than the row's own appears. This fixture serves a canned archive over
# a loopback mock so the real curl+jq+sed path runs offline and deterministic.
#
# Cases, each one a way the rule can silently fail:
#   1. a letter naming its own employer passes — the exclusion must not eat it;
#   2. a letter naming another employer fails, and the message names it;
#   3. a stripped legal suffix still matches — "Globex" convicts "Globex AG";
#   4. a shared prefix does not convict — "Basetenomics" is not "Baseten";
#   5. the German impersonal salutation passes — the corpus that made a
#      positive check impossible must never become a failure;
#   6. a technology mention of a tracked employer passes — "GitLab CI" is a
#      tool discussion, and the bare-token rule refused it on the live 0G
#      letter (measured 2026-12-04: gitlab carries three applied rows);
#   7. an addressee context convicts even a tool-named employer — the fence
#      is the context, not the company;
#   8. an empty text file is a fixture error (rc 2), never a silent pass.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/appflow-addressee.sh"

[ -f "$script" ] || { echo "fixture: no appflow-addressee.sh" >&2; exit 2; }
for cmd in python3 curl jq; do
  command -v "$cmd" >/dev/null || { echo "fixture: no $cmd" >&2; exit 2; }
done

fail=0
note() { if [ "$1" = ok ]; then echo "ok   $2"; else echo "FAIL $2"; fail=1; fi; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; [ -n "${server_pid:-}" ] && kill "$server_pid" 2>/dev/null' EXIT

# The canned archive: Acme GmbH is the row under test; Baseten, Globex AG and
# a parenthesised multiword employer are the foreign names. The shapes mirror
# the live API — application-get answers a list of one, the export a list of
# rows whose company is all the guard reads.
cat >"$tmp/mock.py" <<'PY'
import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

COMPANIES = ["Acme GmbH", "Baseten", "Globex AG", "50Hertz (Elia Group)", "Port", "GitLab"]

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/api/application-get"):
            body = json.dumps([{"company": "Acme GmbH"}]).encode()
        elif self.path.startswith("/api/applications-export"):
            body = json.dumps([{"company": c} for c in COMPANIES]).encode()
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

run() { APPFLOW_API="$api" bash "$script" acme-test "$1" >"$tmp/out" 2>"$tmp/err"; return $?; }

# 1. own employer named — passes
printf 'Dear Acme hiring team, your platform role fits.\n' >"$tmp/letter"
run "$tmp/letter"
[ $? -eq 0 ] && note ok "a letter naming its own employer passes" || note fail "a letter naming its own employer passes"

# 2. foreign employer named — fails and names it
printf 'Dear Baseten team, I have not operated an ML inference platform.\n' >"$tmp/letter"
run "$tmp/letter"
if [ $? -eq 1 ] && grep -q "names Baseten" "$tmp/err"; then
  note ok "a letter naming another employer fails and names it"
else
  note fail "a letter naming another employer fails and names it"
fi

# 3. suffix-stripped core still convicts — Globex for Globex AG
printf 'I would love to join Globex in autumn.\n' >"$tmp/letter"
run "$tmp/letter"
if [ $? -eq 1 ] && grep -q "names Globex" "$tmp/err"; then
  note ok "a legal suffix does not launder the match (Globex AG)"
else
  note fail "a legal suffix does not launder the match (Globex AG)"
fi

# 4. shared prefix does not convict — Basetenomics is not Baseten
printf 'My Basetenomics hobby project aside, the role fits.\n' >"$tmp/letter"
run "$tmp/letter"
[ $? -eq 0 ] && note ok "a shared prefix is not a word match" || note fail "a shared prefix is not a word match"

# 5. the German impersonal corpus passes
printf 'Sehr geehrte Damen und Herren, Ihre Ausschreibung verbindet Kubernetes mit Terraform.\n' >"$tmp/letter"
run "$tmp/letter"
[ $? -eq 0 ] && note ok "the German impersonal salutation passes" || note fail "the German impersonal salutation passes"

# 6. a technology mention of a tracked employer passes: "GitLab CI" discusses
#    a tool, not an addressee. Measured 2026-12-04 on the live 0G letter — the
#    bare-token rule refused honest CI discussion because gitlab carries live
#    rows. The corpus evidence: letters name their employer exactly once, in
#    the salutation, so conviction belongs to addressee contexts.
printf 'My CI history is pipeline-as-code on GitLab CI and GitLab pipelines.\n' >"$tmp/letter"
run "$tmp/letter"
[ $? -eq 0 ] && note ok "a tech mention of a tracked employer passes" || note fail "a tech mention of a tracked employer passes"

# 7. the fence is context-based, not company-based: the same employer name in
#    an addressee context still convicts — a wrong-employer letter does not
#    launder itself by picking a tool-named company.
printf 'I would love to join GitLab in autumn.\n' >"$tmp/letter"
run "$tmp/letter"
if [ $? -eq 1 ] && grep -q "names GitLab" "$tmp/err"; then
  note ok "an addressee context convicts even a tool-named employer"
else
  note fail "an addressee context convicts even a tool-named employer"
fi

# 8. empty text is a fixture error, not a pass
: >"$tmp/letter"
run "$tmp/letter"
[ $? -eq 2 ] && note ok "an empty text file exits 2" || note fail "an empty text file exits 2"

if [ "$fail" -ne 0 ]; then
  echo "FAIL: the addressee guard regressed" >&2
  exit 1
fi
echo "PASS: the addressee guard holds in both directions"
