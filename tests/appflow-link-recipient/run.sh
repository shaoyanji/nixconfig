#!/usr/bin/env bash
# Fixture for the recipient join in sync.py's link() (2026-12-11).
#
# A copy of the application's own outbound mail has the applicant as sender
# and a templated subject, so the company-phrase join structurally cannot
# fire on it — measured over thirteen queued copies 2026-12-11, none naming
# the employer in sender or subject. The join pairs a message whose recipient
# exactly equals the record's recruiterEmail, and the lane it closes is the
# manual linking every copy needed until then.
#
# Cases, each one a way the rule can silently fail:
#   1. an exact recipient match links, case-insensitive — the happy path;
#   2. an address two rows share is refused — it proves nothing about either;
#   3. a subject stating no employment event still links — copies never do,
#      and requiring the event is exactly the gap this join closes;
#   4. empty recipients are a no-op, not a crash;
#   5. a row without recruiterEmail never matches — the evidence is the field;
#   6. whitespace around the address normalises away.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
sync_py="$repo/modules/plugins/appflow/sync.py"

[ -f "$sync_py" ] || { echo "fixture: no sync.py" >&2; exit 2; }
command -v python3 >/dev/null || { echo "fixture: python3 is required" >&2; exit 2; }

python3 - "$sync_py" <<'PY'
import importlib.util, sys

spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

fail = 0
def check(name, got, want):
    global fail
    if got == want:
        print(f"  ok   {name}")
    else:
        print(f"  FAIL {name} (got {got}, wanted {want})")
        fail = 1

rows = [
    {"id": "capitaltg-row", "recruiterEmail": "Jobs@CapitalTG.com"},
    {"id": "shared-one", "recruiterEmail": "hr@shared.example"},
    {"id": "shared-two", "recruiterEmail": "hr@shared.example"},
    {"id": "no-email-row"},
    {"id": "padded-row", "recruiterEmail": "  jobs@padded.example  "},
]

# 1. exact match links, case-insensitive
got = m.recipient_links(rows, [{"messageId": "m1", "recipients": ["jobs@capitaltg.com"], "subject": "Application — Systems Engineer"}])
check("an exact recipient match links, case-insensitive", got, [("m1", "capitaltg-row")])

# 2. shared address refused
got = m.recipient_links(rows, [{"messageId": "m2", "recipients": ["hr@shared.example"]}])
check("an address two rows share is refused", got, [])

# 3. no employment event in the subject still links
got = m.recipient_links(rows, [{"messageId": "m3", "recipients": ["jobs@capitaltg.com"], "subject": ""}])
check("a subject with no employment event still links", got, [("m3", "capitaltg-row")])

# 4. empty recipients are a no-op
got = m.recipient_links(rows, [{"messageId": "m4", "recipients": []}, {"messageId": "m5"}])
check("empty or missing recipients are a no-op", got, [])

# 5. a row without recruiterEmail never matches
got = m.recipient_links(rows, [{"messageId": "m6", "recipients": ["nobody@nowhere.example"]}])
check("an unmatched recipient links nothing", got, [])

# 6. whitespace normalises away
got = m.recipient_links(rows, [{"messageId": "m7", "recipients": ["jobs@padded.example"]}])
check("whitespace around the address normalises", got, [("m7", "padded-row")])

sys.exit(fail)
PY
rc=$?
[ $rc -eq 0 ] && echo "appflow-link-recipient fixture: all cases ok"
exit $rc
