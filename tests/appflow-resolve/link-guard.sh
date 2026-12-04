#!/usr/bin/env bash
# Fixture for sync.py's mail->application link — the two guards and the dry run.
# Offline: `get` and `post` are replaced, so no call reaches the archive. The
# mail that motivated it was measured on 2026-12-03 over 3,000 archived
# messages: the company phrase alone matched 968 of them, 133 to several rows,
# and among the single matches were an Amazon parcel notice, Google's "Security
# alert", a klarmobil contract notice, Reddit newsletters and Vercel sign-ins.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

python3 - "$root/modules/plugins/appflow/sync.py" <<'PY'
import importlib.util
import json
import sys
import tempfile

spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

applications = [
    {"id": "amazon-systems-engineer", "company": "Amazon", "role": "Systems Engineer"},
    {"id": "google-senior-sre-warsaw", "company": "Google", "role": "Staff SRE"},
    {"id": "helsing-platform", "company": "Helsing", "role": "Platform Engineer"},
    {"id": "helsing-group", "company": "Helsing Group", "role": "Platform Engineer"},
    {"id": "netways-cloud", "company": "Netways", "role": "System Engineer"},
    {"id": "filed-row", "company": "Nothing In Particular", "role": "SRE", "message_id": "m-filed"},
]
messages = [
    {"messageId": "m-parcel", "sender": "Amazon.de <versandbestaetigung@amazon.de>",
     "subject": "Dispatched: LEGO DUPLO Interactive"},
    {"messageId": "m-alert", "sender": "Google <no-reply@accounts.google.com>",
     "subject": "Security alert"},
    {"messageId": "m-helsing", "sender": "Helsing <jobs@helsing.ai>",
     "subject": "Thank you for applying to Helsing"},
    {"messageId": "m-netways", "sender": "Nadja Kuehnel <jobs@netways.de>",
     "subject": "Bewerbung als System Engineer"},
    {"messageId": "m-filed", "sender": "A portal <no-reply@portal.example>",
     "subject": "Your receipt"},
]

posted = []


def fake_get(url, timeout=60.0):
    if "/api/applications" in url:
        return applications
    if "/api/list-emails" in url:
        return messages
    return []


def fake_post(url, payload, timeout=60.0):
    posted.append((url, payload))
    return {}


m.get = fake_get
m.post = fake_post

fail = 0


def check(name, got, want):
    global fail
    ok = got == want
    print(f"  {'ok  ' if ok else 'FAIL'} {name}"
          + ("" if ok else f" (got {got!r}, wanted {want!r})"))
    if not ok:
        fail = 1


# Guard 1 is the event vocabulary itself: the employer's name in the sender is
# not evidence that the message is about an application.
check("a parcel notice states no employment event", m.detect_event(messages[0]["subject"]), None)
check("a security alert states no employment event", m.detect_event(messages[1]["subject"]), None)
check("an acknowledgement states a received event",
      (m.detect_event(messages[3]["subject"]) or ("",))[0], "received")

# The default is a dry run: nothing is posted, and the skips are counted.
linked, by_id, ambiguous, no_event = m.link("http://api", 100)
check("the dry run writes no link", posted, [])
check("the dry run counts the one unambiguous match", linked, 1)
check("the dry run counts the record's own message id", by_id, 1)
check("two rows matching one message is skipped, not guessed", ambiguous, 1)
check("the parcel notice, the alert and the receipt state no event", no_event, 3)

# --apply writes exactly the two the dry run counted.
posted.clear()
linked, by_id, ambiguous, no_event = m.link("http://api", 100, apply=True)
paid = {(payload["messageId"], payload["applicationId"]) for _, payload in posted}
check("apply writes two links", len(posted), 2)
check("the acknowledgement lands on the one Netways row",
      ("m-netways", "netways-cloud") in paid, True)
check("a record's own message id still links", ("m-filed", "filed-row") in paid, True)
check("a parcel notice is never linked", any(mid == "m-parcel" for mid, _ in paid), False)
check("a security alert is never linked", any(mid == "m-alert" for mid, _ in paid), False)
check("an ambiguous message is never linked", any(mid == "m-helsing" for mid, _ in paid), False)
check("every write is a link",
      all(url.endswith("/api/application-link") for url, _ in posted), True)

# The discovery fence: an employer the pipeline does not have is only hydrated
# from mail that states an application. A decision names a role this pipeline
# never applied to, so the row it would create is a phantom — and its 0.6
# `discovered` link then reads as evidence for that row. The Anduril stub began
# that way: a 2025 rejection for "Software Engineer, Linux/NixOS" became the row
# the 2026 receipt for a different requisition landed on.
queue = [
    {"messageId": "m-decision-unknown", "sentAt": "2026-11-25",
     "sender": "Nimbus <no-reply@nimbus.example>",
     "subject": "Thank you for applying to Nimbus, Matt!"},
    {"messageId": "m-application-unknown", "sentAt": "2026-11-26",
     "sender": "Vitruvi <jobs@vitruvi.example>",
     "subject": "Thank you for applying to Vitruvi"},
]
bodies = {
    "m-decision-unknown": "After reviewing your application for Software Engineer, "
                          "Linux/NixOS, we have decided not to proceed.",
    "m-application-unknown": "We have received your application for the Senior "
                             "Embedded NixOS Engineer role.",
}


def sync_get(url, timeout=60.0):
    if "/api/agent-queue" in url:
        return queue
    if "/api/applications?" in url:
        return applications
    if "/api/message-applications" in url:
        return []
    if "/api/message-body" in url:
        return [{"bodyPlain": bodies.get(url.rsplit("messageId=", 1)[-1], "")}]
    return []


def ledger_rows(path):
    try:
        return [json.loads(line) for line in open(path, encoding="utf-8") if line.strip()]
    except FileNotFoundError:
        return []


m.get = sync_get
ledger = f"{tempfile.mkdtemp()}/sync-ledger.jsonl"
posted.clear()
m.sync("http://api", False, 100, ledger)
rows = ledger_rows(ledger)
check("the dry run discovers nothing", posted, [])
check("a decision for an unknown employer is refused",
      [row.get("action") for row in rows if row.get("message_id") == "m-decision-unknown"],
      ["would-refuse-decision"])
check("a receipt for an unknown employer is announced, not written",
      [(row.get("action"), row.get("company")) for row in rows
       if row.get("message_id") == "m-application-unknown"],
      [("would-discover", "Vitruvi")])

posted.clear()
open(ledger, "w").close()
m.sync("http://api", True, 100, ledger)
upserts = [payload for url, payload in posted if url.endswith("/api/application-upsert")]
links = [payload for url, payload in posted if url.endswith("/api/application-link")]
check("apply hydrates one row", [row["company"] for row in upserts], ["Vitruvi"])
check("the hydrated row is linked by discovery at 0.6",
      [(row["applicationId"], row["matchedBy"], row["confidence"]) for row in links],
      [("discovered-vitruvi", "discovered", 0.6)])
check("a decision still creates no row",
      any("Nimbus" in json.dumps(row) for row in upserts + links), False)

print("link guard fixture: every case holds" if not fail
      else "link guard fixture: a case does not hold")
sys.exit(fail)
PY
