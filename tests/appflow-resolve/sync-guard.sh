#!/usr/bin/env bash
# Fixture for the sync.py write guard — the path `task agents:apps:set` takes.
# Offline: APPFLOW_ROWS stands in for the archive, no call reaches the network.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat >"$work/rows.json" <<'JSON'
[{"id":"open-row","company":"Acme","role":"SRE","status":"Packet ready — nothing sent","stage":"prep"}]
JSON
export APPFLOW_ROWS="$work/rows.json"
export APPS_DB_WRITE_LOG="$work/writes.log"
unset APPS_DB_WRITE_MAX || true

python3 - "$root/modules/plugins/appflow/sync.py" "$work" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
work = sys.argv[2]
fail = 0
def check(name, got, want):
    global fail
    print(f"  {'ok  ' if got == want else 'FAIL'} {name}" + ("" if got == want else f" (got {got}, wanted {want})"))
    if got != want: fail = 1

fp = m.write_fingerprint("Packet ready — nothing sent")
check("fingerprint is stable and 12 hex", (len(fp), fp == m.write_fingerprint("Packet ready — nothing sent")), (12, True))
check("no expectation is refused", m.guard_write("http://127.0.0.1:9", "open-row", "", "", False), 2)
check("a stage mismatch is refused", m.guard_write("http://127.0.0.1:9", "open-row", "other", "", False), 4)
check("a stale fingerprint is refused", m.guard_write("http://127.0.0.1:9", "open-row", "", "000000000000", False), 4)
check("the right fingerprint passes", m.guard_write("http://127.0.0.1:9", "open-row", "", fp, False), 0)
check("the right stage passes", m.guard_write("http://127.0.0.1:9", "open-row", "prep", "", False), 0)
check("an unknown row is refused", m.guard_write("http://127.0.0.1:9", "nope", "prep", "", False), 2)
check("force skips the expectation", m.guard_write("http://127.0.0.1:9", "open-row", "", "", True), 0)

# --role reaches the payload, and an endpoint that drops it is a failure: the
# status write lands either way, so silence would leave the placeholder in place.
import contextlib, io

def run_update(*extra, echo=None):
    captured = {}

    def fake_post(url, payload, timeout=60.0, bearer=""):
        captured.update(payload)
        captured["bearer"] = bearer
        return [{"id": payload["id"], "role": payload["role"] if echo is None else echo}]

    argv = ["appflow-sync", "--api", "http://127.0.0.1:9", "--update", "open-row",
            "--status", "Applied", "--expect-stage", "prep", *extra]
    original_post, original_argv = m.post, sys.argv
    m.post, sys.argv = fake_post, argv
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            rc = m.main()
    finally:
        m.post, sys.argv = original_post, original_argv
    return rc, captured

rc, payload = run_update()
check("no --role carries empty, keep-current", (rc, payload.get("role")), (0, ""))
rc, payload = run_update("--role", "Senior DevOps Engineer")
check("a role write is accepted", rc, 0)
check("the payload carries the role", payload.get("role"), "Senior DevOps Engineer")
rc, _ = run_update("--role", "Senior DevOps Engineer", echo="SRE")
check("an endpoint that drops the role fails", rc, 3)

# The write route is guarded: main passes APPS_WRITE_BEARER on every update, so
# the fixture has to model the keyword the live call carries.
__import__("os").environ["APPS_WRITE_BEARER"] = "fixture-token"
rc, payload = run_update()
check("the write carries the bearer it was given", (rc, payload.get("bearer")), (0, "fixture-token"))
del __import__("os").environ["APPS_WRITE_BEARER"]
check("no bearer in the environment is an empty bearer", run_update()[1].get("bearer"), "")

log = f"{work}/ceiling.log"
open(log, "w").write("\n".join(f"{int(__import__('time').time())} id-{i}" for i in range(51)) + "\n")
__import__("os").environ["APPS_DB_WRITE_LOG"] = log
check("a runaway loop is refused", m.guard_write("http://127.0.0.1:9", "open-row", "prep", "", False), 5)
check("force overrides the ceiling", m.guard_write("http://127.0.0.1:9", "open-row", "prep", "", True), 0)
print("sync guard fixture: every case holds" if not fail else "sync guard fixture: a case does not hold")
sys.exit(fail)
PY
