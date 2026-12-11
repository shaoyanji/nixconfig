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
linked, by_id, ambiguous, no_event, by_recipient, recipient_skipped = m.link("http://api", 100)
check("the dry run writes no link", posted, [])
check("the dry run counts the one unambiguous match", linked, 1)
check("the dry run counts the record's own message id", by_id, 1)
check("two rows matching one message is skipped, not guessed", ambiguous, 1)
check("the parcel notice, the alert and the receipt state no event", no_event, 3)

# --apply writes exactly the two the dry run counted.
posted.clear()
linked, by_id, ambiguous, no_event, by_recipient, recipient_skipped = m.link("http://api", 100, apply=True)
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

# --relink: the links one row already carries, re-derived by today's rules. The
# sweep writes a class once, so a link made before a rule was fixed keeps it —
# the live tracker showed `sent-proof-2026-12-04` standing as the evidence for
# mail the record's own message_id names. Re-posting refreshes the class; a link
# no rule justifies is named for `apps:unlink` and never cut here.
import contextlib
import io

relink_rows = {
    "acme-sre": {"id": "acme-sre", "company": "Acme", "role": "SRE",
                 "origin": "import", "messageId": "m-receipt"},
    "discovered-acme": {"id": "discovered-acme", "company": "Acme",
                        "role": "undiscovered", "origin": "discovered",
                        "messageId": "m-born"},
}
# The endpoint answers in camelCase whatever the SQL column is called: the first
# live run of this verb read `message_id`, saw nothing, and called every link
# unproven. The fixture models the response, not the schema.
relink_links = {
    "acme-sre": [
        {"messageId": "m-receipt", "sender": "portal <no-reply@portal.example>",
         "subject": "Your receipt", "matchedBy": "body", "confidence": 0.8},
        {"messageId": "m-invite", "sender": "Acme Recruiting <jobs@acme.example>",
         "subject": "Interview invitation", "matchedBy": "sent-proof-2026-12-04",
         "confidence": 0.95},
        {"messageId": "m-relay", "sender": "ATS <no-reply@ats.example>",
         "subject": "Application update", "matchedBy": "company", "confidence": 0.9},
        {"messageId": "m-parcel", "sender": "Amazon <versand@amazon.de>",
         "subject": "Dispatched: LEGO DUPLO", "matchedBy": "company", "confidence": 0.9},
    ],
    "discovered-acme": [
        {"messageId": "m-born", "sender": "Acme <jobs@acme.example>",
         "subject": "Thank you for applying", "matchedBy": "discovered",
         "confidence": 0.6},
    ],
}
relink_bodies = {"m-relay": "Thank you for applying to Acme for the SRE role."}

# The copy we sent is never evidence of the employer, however plainly its body
# names the company: 2026-12-05, a Systems Engineer letter listed Tailscale in
# its stack and re-proved a link on that word. The archive marks it `{sent}`.
relink_rows["outbound-row"] = {"id": "outbound-row", "company": "Acme", "role": "SRE",
                               "origin": "import", "messageId": "m-other"}
relink_links["outbound-row"] = [
    {"messageId": "m-ours", "sender": "Shaoyan Ji <me@example>",
     "subject": "Application — Matt Ji", "matchedBy": "sent-proof-2026-12-04",
     "confidence": 0.95},
]
relink_bodies["m-ours"] = "I would like to work at Acme on the SRE team."


def relink_get(url, timeout=60.0):
    if "/api/application-get" in url:
        row = relink_rows.get(url.split("id=", 1)[-1])
        return [row] if row else []
    if "/api/application-mail" in url:
        return relink_links.get(url.split("applicationId=", 1)[-1].split("&", 1)[0], [])
    if "/api/message-body" in url:
        message_id = url.split("messageId=", 1)[-1]
        return [{
            "bodyPlain": relink_bodies.get(message_id, ""),
            "direction": "out" if message_id == "m-ours" else "in",
        }]
    return []


m.get = relink_get


def run_relink(ident="acme-sre", *extra):
    captured = []

    def fake_post(url, payload, timeout=60.0, bearer=""):
        captured.append((url, payload))
        for row in relink_links.get(payload["applicationId"], []):
            if row["messageId"] == payload["messageId"]:
                row["matchedBy"], row["confidence"] = payload["matchedBy"], payload["confidence"]
        return {}

    argv = ["appflow-sync", "--api", "http://api", "--relink", ident, *extra]
    original_post, original_argv = m.post, sys.argv
    m.post, sys.argv = fake_post, argv
    printed = io.StringIO()
    try:
        with contextlib.redirect_stdout(printed):
            rc = m.main()
    finally:
        m.post, sys.argv = original_post, original_argv
    return rc, captured, printed.getvalue()


rc, written, report = run_relink()
check("the relink dry run exits clean", rc, 0)
check("the relink dry run writes nothing", written, [])
check("the dry run counts all four links", "4 link(s)" in report and "unproven" in report, True)
check("the unproven link names the verb that cuts it",
      "task apps:unlink -- m-parcel acme-sre" in report, True)

rc, written, _ = run_relink("acme-sre", "--apply")
check("apply exits clean", rc, 0)
check("only the links a rule justifies are re-posted",
      [(payload["messageId"], payload["matchedBy"], payload["confidence"])
       for _, payload in written],
      [("m-receipt", "message_id", 1.0), ("m-invite", "company", 0.9),
       ("m-relay", "body", 0.8)])
check("every write is a link for the named record",
      all(url.endswith("/api/application-link") and payload["applicationId"] == "acme-sre"
          for url, payload in written), True)
check("a parcel notice is never re-proved",
      any(payload["messageId"] == "m-parcel" for _, payload in written), False)

rc, written, report = run_relink("acme-sre", "--apply")
check("a refreshed link is not refreshed again", (rc, written), (0, []))
check("the second run reports the links holding", "holds" in report, True)

rc, written, _ = run_relink("discovered-acme", "--apply")
check("discovery provenance outlives a relink", (rc, written), (0, []))

rc, written, _ = run_relink("no-such-row")
check("an unknown row is refused", (rc, written), (2, []))

rc, written, _ = run_relink("outbound-row", "--apply")
check("an outbound copy is not re-proved from its body", (rc, written), (0, []))

print("link guard fixture: every case holds" if not fail
      else "link guard fixture: a case does not hold")
sys.exit(fail)
PY
