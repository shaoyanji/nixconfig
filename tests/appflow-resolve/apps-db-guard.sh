#!/usr/bin/env bash
# Fixture for the apps-db.sh write guard: a write must name the row it expects,
# and a loop past the ceiling is refused by count. Offline — APPFLOW_ROWS stands
# in for the archive, --dry never posts, and APPFLOW_API points at a closed port
# so a case cannot pass by reaching the hub.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
db="$root/scripts/task/apps-db.sh"
work=$(mktemp -d)
stub_pid=""
trap '[ -n "$stub_pid" ] && kill "$stub_pid" 2>/dev/null; rm -rf "$work"' EXIT

export APPFLOW_ROWS="$work/rows.json"
export APPS_DB_WRITE_LOG="$work/writes.log"
export APPFLOW_API="http://127.0.0.1:9"
unset APPS_DB_WRITE_MAX || true

cat >"$APPFLOW_ROWS" <<'JSON'
[{"id":"open-row","company":"Acme","role":"SRE","status":"Packet ready — nothing sent","stage":"prep"},
 {"id":"dead-row","company":"Beta","role":"DevOps","status":"Closed 2026-11-24","stage":"other"},
 {"id":"phantom-row","company":"Acme","role":"undiscovered","status":"Discovered from mail","stage":"applied","linkedMail":2},
 {"id":"phantom-nomail","company":"Gamma","role":"undiscovered","status":"Discovered from mail","stage":"applied","linkedMail":0},
 {"id":"named-row","company":"Acme","role":"SRE","status":"Applied","stage":"applied","linkedMail":1}]
JSON

hash=$(printf '%s' 'Packet ready — nothing sent' | sha256sum | cut -c1-12)
fail=0
note() { printf '  %-4s %s\n' "$1" "$2"; }
check() { if [ "$2" = "$3" ]; then note ok "$1"; else note FAIL "$1 (got $2, wanted $3)"; fail=1; fi; }
run() { set +e; out=$("$db" update "$@" 2>&1); rc=$?; set -e; }

run open-row --status "Closed 2026-11-24"
check "an unguarded write is refused" "$rc" 2
case $out in *--expect-stage*--if-status*) note ok "the refusal names both guards" ;; *) note FAIL "the refusal names both guards: $out" ; fail=1 ;; esac
case $out in *--expect-stage\ prep*) note ok "the refusal quotes the row's stage" ;; *) note FAIL "the refusal quotes the row's stage: $out" ; fail=1 ;; esac

run open-row --status "Closed" --expect-stage other
check "a stage mismatch is refused" "$rc" 4

run open-row --status "Closed" --if-status 000000000000
check "a stale status fingerprint is refused" "$rc" 4

run open-row --status "Closed 2026-11-24 (lead review): dead" --if-status "$hash" --dry
check "a matching fingerprint passes" "$rc" 0
case $out in *'"stage": "other"'*) note ok "the payload carries the derived stage" ;; *) note FAIL "the payload carries the derived stage: $out" ; fail=1 ;; esac
check "a dry run records no write" "$( [ -f "$APPS_DB_WRITE_LOG" ] && wc -l <"$APPS_DB_WRITE_LOG" | tr -d ' ' || echo 0 )" 0

run dead-row --status "Closed again" --force --dry
check "--force alone is accepted" "$rc" 0

# --role: the placeholder-hygiene write. The payload must carry the role, and a
# run without --role must carry it empty, so the endpoint's keep-current rule
# (empty means unchanged) never rewrites what the writer did not name.
run phantom-row --status "Closed" --force --dry --role "Senior DevOps Engineer"
check "a role write is accepted" "$rc" 0
case $out in *'"role": "Senior DevOps Engineer"'*) note ok "the payload carries the role" ;; *) note FAIL "the payload carries the role: $out" ; fail=1 ;; esac

run phantom-row --status "Closed" --force --dry
case $out in *'"role": ""'*) note ok "no --role carries empty, keep-current" ;; *) note FAIL "no --role carries empty, keep-current: $out" ; fail=1 ;; esac

run nope --status "Closed" --force --dry
check "an unknown row exits 1" "$rc" 1

# --- upsert: the widest write gets the same expectation ---------------------
upsert_run() { set +e; out=$("$db" upsert "$@" 2>&1); rc=$?; set -e; }
: >"$APPS_DB_WRITE_LOG"
cat >"$work/existing.json" <<'JSON'
{"id":"open-row","company":"Acme","role":"SRE","status":"Closed 2026-11-24 (lead review): dead","stage":"other"}
JSON
upsert_run "$work/existing.json" --dry
check "an upsert of an existing row without a guard is refused" "$rc" 2
upsert_run "$work/existing.json" --if-status 000000000000 --dry
check "an upsert with a stale fingerprint is refused" "$rc" 4
upsert_run "$work/existing.json" --if-status "$hash" --dry
check "an upsert with the right fingerprint passes" "$rc" 0
upsert_run "$work/existing.json" --expect-stage other --dry
check "an upsert naming the wrong stage is refused" "$rc" 4
upsert_run "$work/existing.json" --expect-stage prep --dry
check "an upsert naming the right stage passes" "$rc" 0
cat >"$work/new.json" <<'JSON'
{"id":"brand-new","company":"New Co","role":"SRE","status":"lead: scouted","stage":"lead"}
JSON
upsert_run "$work/new.json" --dry
check "a new row needs --expect-absent" "$rc" 2
upsert_run "$work/new.json" --expect-absent --dry
check "--expect-absent allows a new row" "$rc" 0
upsert_run "$work/new.json" --force --dry
check "--force still allows a new row" "$rc" 0

# --- add: a new lead needs nothing, but an existing id is an overwrite ------
add_run() { set +e; out=$("$db" add "$@" 2>&1); rc=$?; set -e; }
: >"$APPS_DB_WRITE_LOG"
add_run --id brand-new-2 --company "New Co" --role SRE --dry
check "add of a new id needs no guard" "$rc" 0
add_run --id open-row --company Acme --role SRE --status "Closed" --dry
check "add of an existing id without a guard is refused" "$rc" 2
case $out in *--if-status*) note ok "the add refusal names the fingerprint flag" ;; *) note FAIL "the add refusal names the fingerprint flag: $out" ; fail=1 ;; esac
add_run --id open-row --company Acme --role SRE --status "Closed" --if-status 000000000000 --dry
check "add with a stale fingerprint is refused" "$rc" 4
add_run --id open-row --company Acme --role SRE --status "Closed" --expect-absent --dry
check "add declaring an existing row new is refused" "$rc" 2
add_run --id open-row --company Acme --role SRE --status "Closed" --if-status "$hash" --dry
check "add with the right fingerprint passes" "$rc" 0
add_run --id open-row --company Acme --role SRE --status "Closed" --force --dry
check "add with --force overwrites" "$rc" 0
add_run --id open-row --company Acme --role SRE --status "Closed" --expect-stage prep --dry
check "add names the row by its stage, without a fingerprint" "$rc" 0
add_run --id open-row --company Acme --role SRE --status "Closed" --expect-stage other --dry
check "add naming the wrong stage is refused" "$rc" 4
add_run --id open-row --company Acme --role SRE --status "Closed" --expect-stage prep --if-status 000000000000 --dry
check "a stage that matches does not excuse a stale fingerprint" "$rc" 4
check "no add case wrote" "$( [ -f "$APPS_DB_WRITE_LOG" ] && wc -l <"$APPS_DB_WRITE_LOG" | tr -d ' ' || echo 0 )" 0

# --- archive: a phantom-applied row needs mail proof ------------------------
archive_run() { set +e; out=$("$db" archive "$@" 2>&1); rc=$?; set -e; }
: >"$APPS_DB_WRITE_LOG"
archive_run
check "archive lists the two phantom rows" "$(grep -c '^would \|^UNPROVEN ' <<<"$out")" 2
case $out in *"UNPROVEN  phantom-nomail"*) note ok "a row with no mail proof is named, not written" ;; *) note FAIL "a row with no mail proof is named, not written: $out" ; fail=1 ;; esac
case $out in *"would     phantom-row"*) note ok "a row with mail proof is a candidate" ;; *) note FAIL "a row with mail proof is a candidate: $out" ; fail=1 ;; esac
check "an unproven row keeps archive red" "$rc" 1
check "archive wrote nothing" "$( [ -f "$APPS_DB_WRITE_LOG" ] && wc -l <"$APPS_DB_WRITE_LOG" | tr -d ' ' || echo 0 )" 0
archive_run named-row
check "a row that names its role is not a phantom" "$rc" 0
case $out in *"no phantom-applied rows"*) note ok "a named row leaves the archive silent" ;; *) note FAIL "a named row leaves the archive silent: $out" ; fail=1 ;; esac
archive_run phantom-row
check "one phantom row can be named" "$(grep -c '^would ' <<<"$out")" 1

now=$(date +%s)
for i in $(seq 1 51); do printf '%s id-%s\n' "$now" "$i"; done >"$APPS_DB_WRITE_LOG"
run open-row --status "Closed" --expect-stage prep --dry
check "a runaway loop is refused" "$rc" 5
case $out in *"loop, not a decision"*) note ok "the refusal says why" ;; *) note FAIL "the refusal says why" ; fail=1 ;; esac

printf '%s old\n' "$((now - 3600))" >"$APPS_DB_WRITE_LOG"
run open-row --status "Closed" --expect-stage prep --dry
check "entries outside the window do not count" "$rc" 0

for i in $(seq 1 51); do printf '%s id-%s\n' "$now" "$i"; done >"$APPS_DB_WRITE_LOG"
run open-row --status "Closed" --expect-stage prep --force --dry
check "--force overrides the ceiling" "$rc" 0

# --- link/unlink: the write front, the bearer, and a dry run that cuts nothing
# A stub stands in for the board: reads answer from it, every POST is recorded,
# so the fixture proves the write base and the bearer header rather than
# trusting them. APPFLOW_API alone no longer reaches a write route.
stub_port=$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)
cat >"$work/stub.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
log = sys.argv[2]
class H(BaseHTTPRequestHandler):
    def reply(self, payload):
        body = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        self.reply([{"id": "other-row", "stage": "applied", "company": "Acme"}])
    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        sent = json.loads(self.rfile.read(n) or b"{}")
        with open(log, "a") as f:
            f.write(json.dumps({"path": self.path, "auth": self.headers.get("authorization"), "body": sent}) + "\n")
        self.reply([{"message_id": sent.get("messageId"), "application_id": sent.get("applicationId"),
                     "matched_by": sent.get("matchedBy", "discovered"), "confidence": sent.get("confidence", 1.0)}])
    def log_message(self, *a):
        pass
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 "$work/stub.py" "$stub_port" "$work/posts.log" &
stub_pid=$!
for _ in $(seq 1 50); do
  curl -fsS -m 1 "http://127.0.0.1:$stub_port/api/message-applications" >/dev/null 2>&1 && break
  sleep 0.1
done

export APPFLOW_API="http://127.0.0.1:$stub_port"
export APPS_WRITE_API="http://127.0.0.1:$stub_port"
export APPS_WRITE_BEARER="test-bearer"
link_run() { set +e; out=$("$db" link "$@" 2>&1); rc=$?; set -e; }
unlink_run() { set +e; out=$("$db" unlink "$@" 2>&1); rc=$?; set -e; }
: >"$work/posts.log"

link_run m-ack named-row --matched-by manual-bfl --confidence 1.0
check "a link is dry by default" "$rc" 0
case $out in *"would attach m-ack -> named-row"*) note ok "the dry run names the pair" ;; *) note FAIL "the dry run names the pair: $out" ; fail=1 ;; esac
case $out in *"stays: other-row"*) note ok "the other row the mail answers to is named" ;; *) note FAIL "the other row is named: $out" ; fail=1 ;; esac
check "a dry link writes nothing" "$(wc -l <"$work/posts.log" | tr -d ' ')" 0

link_run m-ack other-row
check "a message already on the target row is refused" "$rc" 1
case $out in *apps:relink*) note ok "the refusal names the verb that rewrites a class" ;; *) note FAIL "the refusal names the verb: $out" ; fail=1 ;; esac

link_run m-ack named-row --matched-by manual-bfl --send
check "a send attaches" "$rc" 0
check "one POST reaches the write front" "$(wc -l <"$work/posts.log" | tr -d ' ')" 1
check "the POST is application-link" "$(jq -r '.path' <"$work/posts.log")" "/api/application-link"
check "the bearer is forwarded" "$(jq -r '.auth' <"$work/posts.log")" "Bearer test-bearer"
check "the class rides the payload" "$(jq -r '.body.matchedBy' <"$work/posts.log")" "manual-bfl"
check "the confidence is a number" "$(jq -r '.body.confidence' <"$work/posts.log")" "1.0"

unlink_run m-ack named-row --send
check "an unlink of a link that does not exist is a typo" "$rc" 1
unlink_run m-ack other-row
check "a dry unlink cuts nothing" "$(wc -l <"$work/posts.log" | tr -d ' ')" 1
unlink_run m-ack other-row --send
check "a send cuts" "$rc" 0
check "the cut goes to application-unlink" "$(jq -r '.path' <"$work/posts.log" | tail -1)" "/api/application-unlink"
check "the cut carries the bearer" "$(jq -r '.auth' <"$work/posts.log" | tail -1)" "Bearer test-bearer"
: >"$work/posts.log"
run open-row --status "Closed" --expect-stage prep --force
check "an update writes" "$rc" 0
check "the update goes to the write front" "$(jq -r '.path' <"$work/posts.log")" "/api/application-update"
check "the update carries the bearer" "$(jq -r '.auth' <"$work/posts.log")" "Bearer test-bearer"

# --- the board header is wired, not exported --------------------------------
# A sweep files through this script in a lane that never exported a secret, and
# the board tests the header rather than who sent it: with APPS_WRITE_BEARER
# unset the key must come from sops. A stub sops answers the extract, so the
# case stays offline, and the recorded header is what nginx compares.
mkdir -p "$work/bin"
cat >"$work/bin/sops" <<'SH'
#!/usr/bin/env bash
printf 'fixture-board-key\n'
SH
chmod +x "$work/bin/sops"
: >"$work/secret.yaml"
: >"$work/posts.log"
set +e
out=$(env -u APPS_WRITE_BEARER PATH="$work/bin:$PATH" NIXCONFIG_SECRETS="$work/secret.yaml" \
  "$db" update open-row --status "Closed" --expect-stage prep --force 2>&1)
rc=$?
set -e
check "an unset bearer still writes" "$rc" 0
check "the key is read from sops" "$(jq -r '.auth' <"$work/posts.log")" "Bearer fixture-board-key"

: >"$work/posts.log"
set +e
out=$(env APPS_WRITE_BEARER= PATH="$work/bin:$PATH" NIXCONFIG_SECRETS="$work/secret.yaml" \
  "$db" update open-row --status "Closed" --expect-stage prep --force 2>&1)
rc=$?
set -e
check "an empty bearer still writes" "$rc" 0
check "an empty bearer sends no header" "$(jq -r '.auth' <"$work/posts.log")" "null"

link_run m-ack
check "link with one argument is refused" "$rc" 2

# --- dedupe: mail elects the survivor, and nothing else does -----------------
# The rule this verb must not break: a status stamp never outranks mail, and a
# group no fact separates is the operator's decision, not a guess. blog-a pair
# carries one mailed row (elected), the khs pair carries none (undecided unless
# --keep names one), beta's survivor is named by --keep against a row holding
# three links (refused), and the declared pair is not a pair at all.
cat >"$work/dedupe-rows.json" <<'JSON'
[{"id":"mail-survivor","company":"Orbem","role":"Expert SRE","status":"Application Received (email 2026-11-23)","stage":"applied","linkedMail":2},
 {"id":"mail-loser","company":"Orbem","role":"Expert SRE","status":"Discovered 2026-12-04 via Rezi search","stage":"scouted","linkedMail":0},
 {"id":"tie-a","company":"KHS","role":"AI Platform Engineer","status":"Applied 2026-12-04 by email to hr@khs.com","stage":"applied","linkedMail":0},
 {"id":"tie-b","company":"KHS","role":"AI Platform Engineer","status":"Blocked 2026-12-04: login on company-site","stage":"prep","linkedMail":0},
 {"id":"heavy","company":"Beta","role":"DevOps","status":"Rejected (email 2026-12-04)","stage":"rejected","linkedMail":3},
 {"id":"light","company":"Beta","role":"DevOps","status":"Packet ready","stage":"prep","linkedMail":0},
 {"id":"decl-a","company":"Acme","role":"SRE","status":"duplicate of decl-b — merged","stage":"duplicate","linkedMail":0},
 {"id":"decl-b","company":"Acme","role":"SRE","status":"Applied","stage":"applied","linkedMail":1},
 {"id":"solo","company":"Gamma","role":"SRE","status":"Applied","stage":"applied","linkedMail":1}]
JSON
APPFLOW_ROWS="$work/dedupe-rows.json"
: >"$work/posts.log"
dedupe_run() { set +e; out=$("$db" dedupe "$@" 2>&1); rc=$?; set -e; }

APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run
check "an undecided pair keeps dedupe red" "$rc" 1
case $out in *"DECIDE    KHS · AI Platform Engineer"*) note ok "the undecided group is named" ;; *) note FAIL "the undecided group is named: $out" ; fail=1 ;; esac
case $out in *"keep      mail-survivor"*) note ok "the mailed row is elected" ;; *) note FAIL "the mailed row is elected: $out" ; fail=1 ;; esac
case $out in *"would     stamp mail-loser duplicate of mail-survivor"*) note ok "the mailless twin is the one stamped" ;; *) note FAIL "the mailless twin is the one stamped: $out" ; fail=1 ;; esac
case $out in *decl-a*|*decl-b*) note FAIL "a declared pair is not a pair" ; fail=1 ;; *) note ok "a declared pair is not a pair" ;; esac
case $out in *solo*) note FAIL "a single row is not a pair" ; fail=1 ;; *) note ok "a single row is not a pair" ;; esac
check "a dry dedupe writes nothing" "$(wc -l <"$work/posts.log" | tr -d ' ')" 0

APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run --keep light
check "a stamp against a row holding more mail is refused" "$rc" 1
case $out in *"REFUSE    heavy holds 3 mail"*) note ok "the refusal names the mail it would bury" ;; *) note FAIL "the refusal names the mail it would bury: $out" ; fail=1 ;; esac
check "a refused plan writes nothing" "$(wc -l <"$work/posts.log" | tr -d ' ')" 0

APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run --keep nope
check "--keep naming no row is a typo" "$rc" 2
APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run --keep solo
check "--keep naming a row outside every pair is a typo" "$rc" 2
APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run some-id
check "a positional argument is refused" "$rc" 2

APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run --keep tie-a
check "--keep decides the group nothing else separates" "$rc" 0
case $out in *"would     stamp tie-b duplicate of tie-a"*) note ok "the keep names the survivor" ;; *) note FAIL "the keep names the survivor: $out" ; fail=1 ;; esac

# The earlier ceiling case leaves 51 recent entries in the log, and an update
# without --force is refused by count; the stamp is not a force, so start clean.
: >"$APPS_DB_WRITE_LOG"
APPFLOW_ROWS="$work/dedupe-rows.json" dedupe_run --keep tie-a --send
check "a send stamps" "$rc" 0
check "one POST per stamped row" "$(wc -l <"$work/posts.log" | tr -d ' ')" 3
check "the stamp is an application-update" "$(jq -r '.path' <"$work/posts.log" | sort -u | tr '\n' ' ')" "/api/application-update "
check "the stamp carries the bearer" "$(jq -r '.auth' <"$work/posts.log" | sort -u)" "Bearer test-bearer"
check "the status names the survivor" "$(jq -r 'select(.body.id=="tie-b") | .body.status | startswith("duplicate of tie-a — ")' <"$work/posts.log")" "true"
check "the stage is the duplicate bucket" "$(jq -r 'select(.body.id=="tie-b") | .body.stage' <"$work/posts.log")" "duplicate"
check "the old status survives the stamp" "$(jq -r 'select(.body.id=="tie-b") | .body.status | test("login on company-site")' <"$work/posts.log")" "true"

if [ "$fail" = 1 ]; then echo "apps-db guard fixture: a case does not hold"; exit 1; fi
echo "apps-db guard fixture: every case holds"
