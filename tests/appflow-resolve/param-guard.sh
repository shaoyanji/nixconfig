#!/usr/bin/env bash
# Fixture for the write-route param contract: a caller's body must name exactly
# the parameters its route declares. A missing key is a 404 with no body — and so
# is an extra one (measured on the live route 2026-12-04), so drift fails loudly
# and is indistinguishable from a missing row. Five write routes are covered —
# application-update, application-upsert, application-link,
# application-document-upsert and the archive's triage-upsert. The last section
# replays the 2026-12-04 failure: a slug-id write whose body dropped `role`.
#
# Both sides are the real artifact. The route side is the .sql file. The caller
# side is what the client actually sends: apps-db.sh prints its payload under
# --dry, the Python call sites are read with ast (a post() whose route argument
# is followed by the body dict, and the mail router's plan, which archive_post
# sends as {"endpoint": …, "payload": {…}} and so has no post() to find), and
# the two shell payloads are the jq literal that sits above their write.
# Offline: --dry never posts, and APPFLOW_API points at a closed port.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
db="$root/scripts/task/apps-db.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export APPFLOW_ROWS="$work/rows.json"
export APPFLOW_API="http://127.0.0.1:9"
export APPS_DB_WRITE_LOG="$work/writes.log"
unset APPS_DB_WRITE_MAX || true

cat >"$APPFLOW_ROWS" <<'JSON'
[{"id":"open-row","company":"Acme","role":"SRE","status":"Packet ready — nothing sent","stage":"prep"},
 {"id":"dept®-agency-software-technology-roles","company":"Agentur","role":"DevOps Engineer","status":"Applied 2026-11-30","stage":"applied"},
 {"id":"stadt-offenburg-it-administrator*in-m-w-d","company":"Stadt Offenburg","role":"IT-Administrator","status":"Applied 2026-11-30","stage":"applied"}]
JSON

update_keys=$("$db" update open-row --status "Applied" --force --dry | jq -c '[keys[]]')
add_keys=$("$db" add --company Acme --role SRE --id param-new --dry | jq -c '[keys[]]')

python3 - "$root" "$update_keys" "$add_keys" <<'PY'
import ast, json, re, sys

root, *argk = sys.argv[1], json.loads(sys.argv[2]), json.loads(sys.argv[3])
update_dry, upsert_dry = argk[0], argk[1]
sql = f"{root}/modules/plugins/appflow/sql"
endpoints = f"{root}/modules/services/email-archive-endpoints"
py = f"{root}/modules/plugins/appflow"

# route → (the SQL that defines it, parameters it declares)
ROUTES = {
    "application-update": (f"{sql}/application-update.sql", 5),
    "application-upsert": (f"{sql}/application-upsert.sql", 21),
    "application-link": (f"{sql}/application-link.sql", 4),
    "application-document-upsert": (f"{sql}/application-document-upsert.sql", 5),
    "triage-upsert": (f"{endpoints}/triage-upsert.sql", 6),
}
PLUGIN_FILES = ("sync.py", "triage.py", "resolve.py")
ROUTER = f"{root}/scripts/task/email-jev-route.py"

def split(text):
    """Parameters the route declares, camelCased the way NpgsqlRest exposes them."""
    text = "\n".join(line.split("--")[0] for line in text.splitlines())
    text = re.sub(r"::[a-z ]*", "", text)
    def camel(name):
        head, *rest = name.split("_")
        return head + "".join(w[:1].upper() + w[1:] for w in rest)
    return {camel(p) for p in re.findall(r":([a-z_][a-z0-9_]*)(?![A-Za-z0-9_])", text)}

def keys_of(node):
    if isinstance(node, ast.Dict) and all(isinstance(k, ast.Constant) for k in node.keys):
        return {k.value for k in node.keys if isinstance(k.value, str)}
    return None

def literal(node, local, module):
    return keys_of(node) or (isinstance(node, ast.Name) and (local.get(node.id) or module.get(node.id))) or None

def dicts(root):
    """name → keys for every dict literal assigned in this scope, loops included."""
    out, stack = {}, list(getattr(root, "body", []))
    while stack:
        node = stack.pop()
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            keys = keys_of(node.value)
            if keys:
                out[node.targets[0].id] = keys
        stack.extend(c for c in ast.iter_child_nodes(node) if not isinstance(c, (ast.FunctionDef, ast.AsyncFunctionDef)))
    return out

def route_of(node):
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.JoinedStr):
        return "".join(v.value for v in node.values if isinstance(v, ast.Constant))
    return ""

def posts(name):
    """Every post(<route>, body) in one plugin module, keyed by route.

    A nested def is reached twice, once through its parent's walk and once on
    its own, so a call site is claimed by its line: counting those twice made
    resolve.py read as four verdicts when it posts three."""
    tree = ast.parse(open(f"{py}/{name}", encoding="utf-8").read())
    module = dicts(tree)
    found = {kind: [] for kind in ROUTES}
    claimed = {kind: set() for kind in ROUTES}
    for fn in ast.walk(tree):
        if not isinstance(fn, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        local = dicts(fn)
        for call in ast.walk(fn):
            if not isinstance(call, ast.Call):
                continue
            f = call.func
            verb = f.attr if isinstance(f, ast.Attribute) else (f.id if isinstance(f, ast.Name) else "")
            if verb != "post":
                continue
            for i, arg in enumerate(call.args):
                r = route_of(arg)
                for kind in ROUTES:
                    if r.endswith("/api/" + kind) and i + 1 < len(call.args):
                        keys = literal(call.args[i + 1], local, module)
                        site = (call.lineno, call.col_offset)
                        if keys and site not in claimed[kind]:
                            claimed[kind].add(site)
                            found[kind].append((fn.name, keys))
    return found

def plans():
    """The mail router writes through archive_post(plan["endpoint"], plan["payload"]),
    so its body is a dict in a returned plan, never an argument to post()."""
    tree = ast.parse(open(ROUTER, encoding="utf-8").read())
    found = {kind: [] for kind in ROUTES}
    for node in ast.walk(tree):
        if not isinstance(node, ast.Dict):
            continue
        pairs = {
            k.value: v
            for k, v in zip(node.keys, node.values)
            if isinstance(k, ast.Constant) and isinstance(k.value, str)
        }
        endpoint = pairs.get("endpoint")
        if not isinstance(endpoint, ast.Constant) or not isinstance(endpoint.value, str):
            continue
        for kind in ROUTES:
            keys = keys_of(pairs.get("payload", ast.Constant(None)))
            if endpoint.value == kind and keys:
                found[kind].append(("write_plan", keys))
    return found

def jq_literal_before(path, anchor):
    """The single-quoted jq object a shell caller builds just above its write."""
    text = open(path, encoding="utf-8").read()
    at = text.index(anchor)
    start = text.rindex("'{", 0, at)
    body = text[start + 2 : text.index("}'", start)]
    return {m.group(1) for m in re.finditer(r"([A-Za-z][A-Za-z0-9]*)\s*:\s*\(?\$", body)}

params = {kind: split(open(path, encoding="utf-8").read()) for kind, (path, _) in ROUTES.items()}

fail = 0
def check(label, got, want):
    global fail
    if got == want:
        print(f"  ok   {label}")
    else:
        print(f"  FAIL {label} (got {got}, wanted {want})")
        fail = 1

def compare(label, want, got):
    global fail
    extra, missing = sorted(got - want), sorted(want - got)
    if not extra and not missing:
        print(f"  ok   {label}: {len(got)} keys")
        return
    print(f"  FAIL {label}: extra={extra or '-'} missing={missing or '-'}")
    fail = 1

for kind, (_, declared) in ROUTES.items():
    check(f"{kind} declares {declared} params", len(params[kind]), declared)

calls = {name: posts(name) for name in PLUGIN_FILES}
plans = plans()

check("sync.py posts 3 update bodies", len(calls["sync.py"]["application-update"]), 3)
check("resolve.py posts 1 update body", len(calls["resolve.py"]["application-update"]), 1)
check("sync.py posts 2 upsert bodies", len(calls["sync.py"]["application-upsert"]), 2)
check("triage.py posts 1 upsert body", len(calls["triage.py"]["application-upsert"]), 1)
check("sync.py posts 5 link bodies", len(calls["sync.py"]["application-link"]), 5)
check("resolve.py posts 1 link body", len(calls["resolve.py"]["application-link"]), 1)
check("resolve.py posts 3 triage verdicts", len(calls["resolve.py"]["triage-upsert"]), 3)
check("sync.py posts 2 triage verdicts (availability, question)", len(calls["sync.py"]["triage-upsert"]), 2)
check("triage.py posts 1 document body", len(calls["triage.py"]["application-document-upsert"]), 1)
check("the mail router plans 1 triage verdict", len(plans["triage-upsert"]), 1)

compare("apps-db.sh update --dry", params["application-update"], set(update_dry))
compare("apps-db.sh add --dry", params["application-upsert"], set(upsert_dry))
compare("apps-db.sh link payload", params["application-link"],
        jq_literal_before(f"{root}/scripts/task/apps-db.sh", "write_post application-link"))
compare("appflow-docs.sh document payload", params["application-document-upsert"],
        jq_literal_before(f"{root}/scripts/task/appflow-docs.sh", "/api/application-document-upsert"))

for name, found in calls.items():
    for kind, bodies in found.items():
        for fn, keys in bodies:
            compare(f"{name} {fn} → {kind}", params[kind], keys)
for kind, bodies in plans.items():
    for fn, keys in bodies:
        compare(f"email-jev-route.py {fn} → {kind}", params[kind], keys)

# Every route must flag a body that names a key its SQL does not declare and one
# that omits a key it does — a route whose comparison never runs passes by
# accident, and a route added above without a body reaches this with the SQL set
# and nothing to prove it.

def flags(got, wanted):
    global fail
    saved, fail = fail, 0
    buf, sys.stdout = sys.stdout, __import__("io").StringIO()
    compare("probe", wanted, got)
    said, sys.stdout = sys.stdout.getvalue(), buf
    fail = saved
    return said

flag = 0
for kind, wanted in params.items():
    drop = "id" if "id" in wanted else sorted(wanted)[0]
    for label, got in (("an unknown key", wanted | {"notAParam"}), ("a missing key", wanted - {drop})):
        if not flags(got, wanted):
            print(f"  FAIL {kind} did not flag {label}")
            flag = 1
if not flag:
    print(f"  ok   every route flags an unknown and a missing key ({len(params)} routes)")
fail = fail or flag

# The failing slug-id write, 2026-12-04. resolve.py re-sent a body that looked
# right for a readable slug row and got an empty 404, which reads as "no such
# row": NpgsqlRest refuses a body that does not name exactly the route's
# parameters before the SQL runs. Replayed here against a stub that answers the
# measured way — the exact key set is 200 and returns the row, anything else is
# a 404 with no body — beside the payload apps-db.sh builds for two ids the
# archive really holds, one with `®` and one with `*`.

import http.server, os, subprocess, threading, urllib.error, urllib.parse, urllib.request

db = f"{root}/scripts/task/apps-db.sh"
declared = params["application-update"]
slugs = ["dept®-agency-software-technology-roles", "stadt-offenburg-it-administrator*in-m-w-d"]
posted = []

class Route(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}")
        posted.append(body)
        if set(body) != declared:
            self.send_response(404)
            self.send_header("content-length", "0")
            self.end_headers()
            return
        out = json.dumps([{"id": body["id"], "company": "Acme", "role": body["role"],
                           "status": body["status"], "stage": body["stage"],
                           "nextAction": body["nextAction"]}]).encode()
        self.send_response(200)
        for head, value in (("content-type", "application/json"), ("content-length", str(len(out)))):
            self.send_header(head, value)
        self.end_headers()
        self.wfile.write(out)
    def log_message(self, *a):
        pass

route = http.server.HTTPServer(("127.0.0.1", 0), Route)
threading.Thread(target=route.serve_forever, daemon=True).start()
write_api = f"http://127.0.0.1:{route.server_address[1]}"
url = f"{write_api}/api/application-update"
log = os.environ["APPS_DB_WRITE_LOG"]

def post(target, body):
    req = urllib.request.Request(target, data=json.dumps(body).encode(),
                                 headers={"content-type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()

prefix = {"id": slugs[0], "status": "Applied 2026-12-04", "stage": "applied", "nextAction": "none"}
code, said = post(url, prefix)
check("a slug-id body without role is the 404 the fleet hit", code, 404)
check("that 404 carries no body", said, b"")
posted.clear()

check("the slug ids differ from their percent-encoded form",
      [s for s in slugs if urllib.parse.quote(s, safe="") == s], [])

for slug in slugs:
    open(log, "w").close()
    run = subprocess.run([db, "update", slug, "--status", "Applied 2026-12-04 via the fixture",
                          "--expect-stage", "applied"],
                         env={**os.environ, "APPS_WRITE_API": write_api, "APPS_WRITE_BEARER": "fixture"},
                         capture_output=True, text=True)
    check(f"apps-db.sh writes {slug}", run.returncode, 0)
    sent = posted[-1] if posted else {}
    check(f"the id rides the body verbatim ({slug})", sent.get("id"), slug)
    check(f"the body names exactly the declared params ({slug})", set(sent), declared)
    check(f"the accepted write is the only one counted ({slug})",
          len(open(log).read().splitlines()), 1)
route.shutdown()

print("param guard fixture: every case holds" if not fail else "param guard fixture: a case does not hold")
sys.exit(fail)
PY
