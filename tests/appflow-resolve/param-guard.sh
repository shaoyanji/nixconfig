#!/usr/bin/env bash
# Fixture for the write-route param contract: a caller's body must name exactly
# the parameters `application-update.sql` / `application-upsert.sql` declare.
# A missing key is a 404 with no body; an unknown key is ignored, so drift is
# silent. The route side is the SQL file, the caller side is the real payload —
# apps-db.sh prints it under --dry, and the Python call sites are read with ast.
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
[{"id":"open-row","company":"Acme","role":"SRE","status":"Packet ready — nothing sent","stage":"prep"}]
JSON

update_keys=$("$db" update open-row --status "Applied" --force --dry | jq -c '[keys[]]')
add_keys=$("$db" add --company Acme --role SRE --id param-new --dry | jq -c '[keys[]]')

python3 - "$root" "$update_keys" "$add_keys" <<'PY'
import ast, json, re, sys

root, *argk = sys.argv[1], json.loads(sys.argv[2]), json.loads(sys.argv[3])
update_dry, upsert_dry = argk[0], argk[1]
sql = f"{root}/modules/plugins/appflow/sql"
py = f"{root}/modules/plugins/appflow"

def split(text):
    """Parameters the route declares, camelCased the way NpgsqlRest exposes them."""
    text = "\n".join(line.split("--")[0] for line in text.splitlines())
    text = re.sub(r"::[a-z ]*", "", text)
    def camel(name):
        head, *rest = name.split("_")
        return head + "".join(w[:1].upper() + w[1:] for w in rest)
    return {camel(p) for p in re.findall(r":([a-z_][a-z0-9_]*)", text)}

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

def route(node):
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.JoinedStr):
        return "".join(v.value for v in node.values if isinstance(v, ast.Constant))
    return ""

def sites(name):
    tree = ast.parse(open(f"{py}/{name}", encoding="utf-8").read())
    module = dicts(tree)
    found = {"application-update": [], "application-upsert": []}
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
                r = route(arg)
                for kind in found:
                    if r.endswith(kind) and i + 1 < len(call.args):
                        keys = literal(call.args[i + 1], local, module)
                        if keys:
                            found[kind].append((fn.name, keys))
    return found

update = split(open(f"{sql}/application-update.sql", encoding="utf-8").read())
upsert = split(open(f"{sql}/application-upsert.sql", encoding="utf-8").read())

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

check("application-update declares 5 params", len(update), 5)
check("application-upsert declares 21 params", len(upsert), 21)

calls = {name: sites(name) for name in ("sync.py", "triage.py", "resolve.py")}
check("sync.py posts 3 update bodies", len(calls["sync.py"]["application-update"]), 3)
check("resolve.py posts 1 update body", len(calls["resolve.py"]["application-update"]), 1)
check("sync.py posts 2 upsert bodies", len(calls["sync.py"]["application-upsert"]), 2)
check("triage.py posts 1 upsert body", len(calls["triage.py"]["application-upsert"]), 1)

compare("apps-db.sh update --dry", update, set(update_dry))
compare("apps-db.sh add --dry", upsert, set(upsert_dry))
for name, found in calls.items():
    want = update if "update" in name or name == "resolve.py" else upsert
    for kind, bodies in found.items():
        for fn, keys in bodies:
            compare(f"{name} {fn} → {kind}", update if kind == "application-update" else upsert, keys)

# The comparator itself has to be able to fail, or every case above passes by
# accident.
want = {"id", "nextAction", "role", "stage", "status"}

def flags(got):
    global fail
    saved, fail = fail, 0
    buf, sys.stdout = sys.stdout, __import__("io").StringIO()
    compare("probe", want, got)
    said, sys.stdout = sys.stdout.getvalue(), buf
    fail = saved
    return said

flag = 0
for label, got in (("an unknown key", want | {"extra"}), ("a missing key", want - {"status"})):
    said = flags(got)
    if not said:
        print(f"  FAIL the comparator did not flag {label}")
        flag = 1
if not flag:
    print("  ok   an unknown key and a missing key are both refused")
fail = fail or flag

print("param guard fixture: every case holds" if not fail else "param guard fixture: a case does not hold")
sys.exit(fail)
PY
