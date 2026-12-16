#!/usr/bin/env python3
"""Load the job pipeline into the archive database and link it to mail.

The verbs, all idempotent:

* `--file <json|->` reads the workflow's `data/applications.json` and upserts one
  `applications` row per record, deriving `stage` with the same rules
  `task apps:overview` applies, so the CLI and the database agree.
* `--link` matches archived mail to applications by company, and by the record's
  own `message_id` where it has one. A link is evidence, never a verdict: it is
  written with `matched_by` and a confidence, and it never removes another link.
* `--relink <id>` re-derives the evidence on the links one record already
  carries and re-posts the class the current rules read (`message_id`,
  `company`, `body`). A link no rule justifies is named for `apps:unlink`
  rather than cut.
* `--sync` reads the queue the triage hands over, writes the status the mail
  proves, and closes the message either way: an alert from a lifecycle sender is
  bulk rather than lifecycle, and an acknowledgement that arrives after the
  application was logged moves nothing — both leave the queue instead of
  reappearing on the next run.
* `--report` prints the pipeline and the applications whose mail is still open.

A draft is the safe half of sending: `--draft` writes a message into the
mailbox's Drafts folder, where a person reads, edits or discards it. Nothing here
can send mail, so an agent may draft freely and report that a draft exists with
its attachment rather than claiming anything was mailed.

The importer talks to the loopback API only. It never touches the mailbox and
never edits the workflow's JSON: docs/email-archive.md.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import time
import sys
import urllib.error
import urllib.parse
import urllib.request
from email.message import EmailMessage
from email.utils import formatdate, make_msgid

# A record whose `company` is really a role ("AI Generative Engineer German") would
# otherwise match every recruiter reply, because those words are in the subject of
# all of them. Measured on the live pipeline: one such record absorbed ~30 mail.
ROLE_WORDS = {
    "ai",
    "generative",
    "engineer",
    "engineering",
    "developer",
    "german",
    "english",
    "senior",
    "junior",
    "manager",
    "architect",
    "software",
    "data",
    "ml",
    "lead",
    "intern",
    "specialist",
    "consultant",
    "general",
    "track",
}

LEGAL_SUFFIXES = {
    "gmbh",
    "mbh",
    "ag",
    "kg",
    "ug",
    "se",
    "ohg",
    "gbr",
    "inc",
    "ltd",
    "llc",
    "co",
    "corp",
    "company",
    "group",
    "the",
    "and",
    "und",
    "der",
    "die",
    "das",
}


# A status is prose, so a stage word appears in it at least as often as something
# the row is *not*: "lead — no mail from Liquid Reply exists … the previous stage
# came from a Seesaw receipt". Searching the bare word put that row at interview
# on 2026-11-26, and it only left the queue once the status was reworded by hand.
# These two patterns subtract the negated and the historical mention before the
# interview rule reads the text, the way `detect_event` subtracts its boilerplate.
STAGE_NEGATION = re.compile(
    r"\b(?:no|not|never|without|kein(?:e|en|er|em|es)?|ohne|nicht)\b"
    # The window is three words, not a clause: German splits the phrase
    # ("keine Einladung zum Vorstellungsgespräch"), while a real invitation
    # that happens to open with a negation ("Keine Sorge, wir laden dich zum
    # Vorstellungsgespräch ein") keeps more than three words between.
    r"(?:\s+[^\s.;:!?]+){0,3}\s+"
    r"(?:interview\w*|vorstellungsgespr\w*|einladung\w*|invit\w*|trial\w*|warteliste|probearbeit)"
)
# "the previous stage came from …" states provenance, not the current stage, so
# the clause cannot be evidence of an interview even when the word appears in it.
STAGE_HISTORY = re.compile(
    r"(?:previous|prior|earlier)\s+(?:stage|status|bucket)\b[^.;:!?]{0,120}"
    r"|(?:stage|status)\s+(?:came|comes|was)\s+from\b[^.;:!?]{0,120}"
)


WRITE_LOG = os.path.expanduser("~/.local/state/appflow/apps-db-writes.log")
WRITE_MAX = 50


def write_fingerprint(status: str) -> str:
    """The 12 hex a caller passes as --if-status; the text only, no newline."""
    return hashlib.sha256((status or "").encode("utf-8")).hexdigest()[:12]


def recent_writes(log: str) -> int:
    try:
        cutoff = time.time() - 600
        with open(log, encoding="utf-8") as fh:
            return sum(1 for line in fh
                       if (parts := line.split()) and parts[0].isdigit() and int(parts[0]) >= cutoff)
    except OSError:
        return 0


def record_write(log: str, ident: str) -> None:
    try:
        os.makedirs(os.path.dirname(log), exist_ok=True)
        with open(log, "a", encoding="utf-8") as fh:
            fh.write(f"{int(time.time())} {ident}\n")
    except OSError:
        pass


def guard_write(api: str, ident: str, expect_stage: str, expect_hash: str, force: bool) -> int:
    """0 to proceed, else the exit code `--update` must return.

    `agents:apps:set` reaches the table through this function, not through
    apps-db.sh, so the expectation lives here as well: the write must name the
    row it believes it is writing over.
    """
    log = os.environ.get("APPS_DB_WRITE_LOG") or WRITE_LOG
    if force:
        return 0
    ceiling = int(os.environ.get("APPS_DB_WRITE_MAX", WRITE_MAX))
    if recent_writes(log) >= ceiling:
        print(f"appflow-sync: refusing {ident} — {ceiling}+ writes in ten minutes: a loop, not a decision",
              file=sys.stderr)
        return 5
    row = None
    fixture = os.environ.get("APPFLOW_ROWS")
    if fixture and os.path.exists(fixture):
        try:
            rows = json.load(open(fixture, encoding="utf-8"))
            row = next((r for r in rows if r.get("id") == ident), None)
        except (OSError, ValueError):
            row = None
    else:
        try:
            row = (get(f"{api}/api/application-get?id={urllib.parse.quote(ident)}") or [None])[0]
        except Exception:
            row = None
    if not row:
        print(f"appflow-sync: refusing {ident} — no such row; --force if you are sure", file=sys.stderr)
        return 2
    current_hash = write_fingerprint(row.get("status") or "")
    current_stage = row.get("stage") or ""
    if expect_hash and expect_hash != current_hash:
        print(f"appflow-sync: refusing {ident} — the status changed since you read it "
              f"(now {current_hash}, you gave {expect_hash})", file=sys.stderr)
        return 4
    if expect_stage and expect_stage != current_stage:
        print(f"appflow-sync: refusing {ident} — the row is in '{current_stage}', "
              f"you asked to write only '{expect_stage}'", file=sys.stderr)
        return 4
    if not expect_stage and not expect_hash:
        print(f"appflow-sync: refusing {ident} — name what the row is now: "
              f"--expect-stage {current_stage}, --if-status {current_hash}, or --force", file=sys.stderr)
        return 2
    return 0


def stage_of(status: str) -> str:
    """The bucket `task apps:overview` prints, lowercased for a stable column."""
    text = (status or "").lower()
    prose = STAGE_HISTORY.sub(" ", STAGE_NEGATION.sub(" ", text))
    # A decision prefix outranks the prose: "Rejected 2026-12-09 — the interview on
    # 2026-12-08 did not go forward" names the stage the row left, not the one it is
    # in, and `rejected` is terminal. Reading the prose first re-bucketed such a row
    # as an interview on 2026-12-09, silently, while its status said otherwise.
    if text.startswith("rejected"):
        return "rejected"
    if re.search(r"\binterview|\btrial\b|\bwarteliste", prose):
        return "interview"
    # An acknowledgement is the proof of submission, so it lands in `applied`
    # rather than falling through to "other" — every ATS states it as
    # "Application Received", never as "Applied".
    if text.startswith("applied") or text.startswith("application received"):
        return "applied"
    if text.startswith("lead") or text.startswith("rezi"):
        return "lead"
    # A row a sweep found and a packet has not started: "Scouted 2026-11-25 — …"
    # is its own bucket, so the tracker can separate supply from work in flight.
    if text.startswith("scout"):
        return "scouted"
    # A scouted lead that was read and set aside: "Parked 2026-11-25 — …" has to
    # stay its own bucket, because `other` already holds every artifact the mail
    # dragged in and the decision to not pursue a role is the record worth keeping.
    if text.startswith("park"):
        return "parked"
    if "screening" in text or "follow-up required" in text:
        return "screening"
    # `manual` and `contacted` are stages a person sets, and the status text says
    # so ("Manual record — entered …", "Contacted — recorded …"). With no branch
    # they fell to `other`, so rewriting a status through this route silently
    # reclassified those rows. `scripts/task/apps-db.sh` carries the same rules;
    # changing one without the other is the drift its header warns about.
    if text.startswith("manual"):
        return "manual"
    if text.startswith("contacted"):
        return "contacted"
    # "Duplicate of …" is the stage the upsert writes for a merged row; with no
    # branch it fell to `other` and a rewrite silently reclassified it.
    if text.startswith("duplicate"):
        return "duplicate"
    if re.search(r"draft|packet|\bjd\b", text):
        return "prep"
    return "other"


def normalize(text: str) -> str:
    return re.sub(r"[^a-z0-9 ]+", " ", (text or "").lower()).strip()


def company_key(company: str) -> str:
    """The phrase to look for in a message, or "" when the record cannot identify
    an employer (a role name, a single generic word). A wrong join is worse than
    no join: the pipeline reads as one employer's mail if it points elsewhere."""
    words = [w for w in normalize(company).split() if w not in LEGAL_SUFFIXES]
    distinctive = [w for w in words if w not in ROLE_WORDS and len(w) >= 4]
    if not distinctive:
        return ""
    return " ".join(words)


def get(url: str, timeout: float = 60.0) -> object:
    with urllib.request.urlopen(url, timeout=timeout) as response:
        return json.loads(response.read().decode() or "null")


def post(url: str, payload: dict, timeout: float = 60.0, bearer: str = "") -> object:
    headers = {"content-type": "application/json"}
    if bearer:
        headers["Authorization"] = f"Bearer {bearer}"
    request = urllib.request.Request(
        url,
        data=json.dumps(payload).encode(),
        headers=headers,
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        body = response.read().decode() or "null"
    return json.loads(body)


def upsert(api: str, records: list[dict]) -> int:
    """One POST per record. Every parameter is sent on every call: NpgsqlRest
    answers a missing key with a 404, so a sparse record is padded with nulls."""
    written = 0
    for record in records:
        # JSON keys are camelCased (the same convention the responses use), so the
        # record's snake_case fields are translated here rather than at each use.
        # A key NpgsqlRest does not know is a 404 with no body.
        payload = {
            "id": record.get("id"),
            "company": record.get("company") or "unknown",
            "role": record.get("role") or "unknown",
            "category": record.get("category") or "other",
            "language": record.get("language") or "en",
            "fit": record.get("fit"),
            "status": record.get("status") or "",
            "stage": stage_of(record.get("status") or ""),
            "nextAction": record.get("next_action"),
            "applyUrl": record.get("apply_url"),
            "coverLetterUrl": record.get("cover_letter_url"),
            "resumeUrl": record.get("resume_url"),
            "gmail": record.get("gmail"),
            "reviewFlag": record.get("review_flag"),
            "notes": record.get("notes"),
            "folderPath": record.get("folder_path"),
            "messageId": record.get("message_id"),
            "recruiterEmail": record.get("recruiter_email"),
            "createdAt": record.get("created_at"),
            "updatedAt": record.get("updated_at"),
            "origin": record.get("origin") or "import",
        }
        if not payload["id"]:
            print(f"skip record with no id: {payload['company']}", file=sys.stderr)
            continue
        post(f"{api}/api/application-upsert", payload)
        written += 1
    return written



def recipient_links(export_rows: list, messages: list) -> list:
    """(message_id, application_id) pairs an exact recipient match proves.

    A copy of the application's own outbound mail has the applicant as its
    sender, so the company phrase can never fire on it: the employer exists
    only in the recipient list (measured 2026-12-11 over the thirteen queued
    copies, none of which named the employer in sender or subject). Exact
    equality against the record's recruiterEmail is the evidence — stricter
    than the phrase join above — and exactly one matching record is the
    guard: an address two rows share proves nothing about either. No
    employment event is required of the subject, because a copy states none.
    """
    by_addr = {}
    for row in export_rows:
        addr = (row.get("recruiterEmail") or "").strip().lower()
        if addr:
            by_addr.setdefault(addr, set()).add(row["id"])
    out = []
    for message in messages:
        hits = set()
        for recipient in message.get("recipients") or []:
            hits |= by_addr.get((recipient or "").strip().lower(), set())
        if len(hits) == 1:
            out.append((message["messageId"], next(iter(hits))))
    return out


def link(api: str, limit: int, apply: bool = False) -> tuple[int, int, int, int]:
    """Attach an archived message to the application it belongs to.

    Dry unless `apply`. The employer's name appearing in the sender and the
    subject is the only join, and on its own it is not enough: measured over
    the 3,000 archived messages on 2026-12-03 it matched 968 of them, 133 to
    several records at once, and among the single matches were an Amazon parcel
    notice filed under the Amazon application, Google's "Security alert" under
    google-senior-sre-warsaw, a klarmobil contract notice, Reddit newsletters
    and Vercel sign-ins. A wrong join reads as one employer's mail under
    another's record and `application-link` has no undo, so two guards run
    before anything is written:

      1. the subject states an employment event (`detect_event`) — a parcel
         notice and a security alert state none, and an employer's name in the
         sender is not evidence that this is about an application;
      2. exactly one record matches — Helsing's acknowledgement matches eight
         of them, and a message filed under the wrong one is worse than a mail
         left unlinked, which is the state the sync already survives.

    Returns (linked by company phrase, linked by the record's own message id,
    skipped for several matches, skipped for no employment event).
    """
    applications = get(f"{api}/api/applications?lim=5000") or []
    messages = get(f"{api}/api/list-emails?lim={limit}") or []
    if not applications or not messages:
        return 0, 0, 0, 0

    # One rule: the employer's name appears in the sender or the subject. Token
    # matching was removed after it filed one application's mail under unrelated
    # companies, and a diluted guess is the one thing this join must not do.
    keys = [
        (application["id"], company_key(application.get("company") or ""))
        for application in applications
    ]
    keys = [(application_id, phrase) for application_id, phrase in keys if phrase]

    linked = 0
    ambiguous = 0
    no_event = 0
    for message in messages:
        subject = message.get("subject") or ""
        if detect_event(subject) is None:
            no_event += 1
            continue
        haystack = normalize(f"{message.get('sender') or ''} {subject}")
        if not haystack:
            no_event += 1
            continue
        matches = [
            application_id
            for application_id, phrase in keys
            if len(phrase) >= 4 and phrase in haystack
        ]
        if len(matches) != 1:
            ambiguous += 1
            continue
        if apply:
            post(
                f"{api}/api/application-link",
                {
                    "messageId": message["messageId"],
                    "applicationId": matches[0],
                    "matchedBy": "company",
                    "confidence": 0.9,
                },
            )
        linked += 1

    # A record's own message_id is not a guess: it is the message the workflow
    # filed the application from.
    known = {message["messageId"] for message in messages}
    by_message_id = 0
    for application in applications:
        message_id = application.get("message_id")
        if message_id and message_id in known:
            if apply:
                post(
                    f"{api}/api/application-link",
                    {
                        "messageId": message_id,
                        "applicationId": application["id"],
                        "matchedBy": "message_id",
                        "confidence": 1.0,
                    },
                )
            by_message_id += 1
    # The recipient join: outbound copies the phrase join cannot see. The
    # export endpoint carries recruiterEmail; /api/applications does not.
    export_rows = get(f"{api}/api/applications-export") or []
    by_recipient = 0
    recipient_skipped = 0
    for message_id, application_id in recipient_links(export_rows, messages):
        existing = get(f"{api}/api/message-applications?messageId={urllib.parse.quote(message_id)}") or []
        if any(row.get("id") == application_id or row.get("applicationId") == application_id for row in existing):
            recipient_skipped += 1
            continue
        if apply:
            post(
                f"{api}/api/application-link",
                {
                    "messageId": message_id,
                    "applicationId": application_id,
                    "matchedBy": "recipient",
                    "confidence": 0.95,
                },
            )
        by_recipient += 1
    return linked, by_message_id, ambiguous, no_event, by_recipient, recipient_skipped


def relink(api: str, application_id: str, apply: bool = False) -> dict:
    """Re-derive the evidence on the links one record already carries.

    `link` sweeps and `--sync` only reaches mail that is attached to nothing, so
    a link written by an older rule keeps the class it was written with: the
    tracker then shows `sent-proof-2026-12-04` or a `body` guess as the proof for
    a message the record's own `message_id` names. Re-posting is the repair,
    because `application-link` refreshes on conflict; a link no current rule
    justifies is reported for `apps:unlink` and never cut here — a deleted link
    is the one write the archive cannot reconstruct from the mail.

    Dry unless `apply`, like every other verb.
    """
    quoted = urllib.parse.quote(application_id, safe="")
    record = (get(f"{api}/api/application-get?id={quoted}") or [None])[0]
    if not record:
        return {"application": application_id, "error": "no such row", "links": 0,
                "refreshed": [], "unchanged": [], "unproven": []}
    links = get(f"{api}/api/application-mail?applicationId={quoted}&lim=200") or []
    filed = record.get("messageId") or record.get("message_id") or ""
    phrase = company_key(record.get("company") or "")
    refreshed: list[dict] = []
    unchanged: list[dict] = []
    unproven: list[dict] = []
    for linked_message in links:
        # Every response is camelCased while the SQL files are snake_case, so a
        # read keyed on the column name silently sees an empty string.
        message_id = linked_message.get("messageId") or linked_message.get("message_id") or ""
        matched_by = linked_message.get("matchedBy") or linked_message.get("matched_by") or ""
        subject = linked_message.get("subject") or ""
        sender = linked_message.get("sender") or ""
        row = {"messageId": message_id, "matchedBy": matched_by,
               "confidence": linked_message.get("confidence"), "subject": subject,
               "was": matched_by}
        # `discovered` is provenance, not a guess: this mail is what created the
        # row, and a relink restating it as the weaker `message_id` class would
        # lose the only record of where the row came from.
        if matched_by == "discovered" and message_id == filed:
            unchanged.append(row)
            continue
        derived = ("message_id", 1.0) if filed and message_id == filed else None
        if derived is None and phrase and detect_event(subject) and phrase in normalize(
                f"{sender} {subject}"):
            derived = ("company", 0.9)
        # The ATS relay names the employer in the body, not the sender, which is
        # why the sweep reads the body before it gives up on a message. The read
        # is made only when the two cheaper rules were silent.
        if derived is None and phrase:
            message = (get(
                f"{api}/api/message-body?messageId={urllib.parse.quote(message_id, safe='')}"
            ) or [{}])[0] or {}
            body = message.get("bodyPlain") or ""
            # The copy we sent is the applicant's prose, so it is no evidence of
            # the employer: a letter that lists the company's product is not a
            # mail from the company (2026-12-05).
            outbound = (message.get("direction") or "in") == "out"
            if not outbound and detect_event(f"{subject}\n{body}") and phrase in normalize(f"{sender} {subject} {body}"):
                derived = ("body", 0.8)
        if derived is None:
            unproven.append(row)
            continue
        row["matchedBy"], row["confidence"] = derived
        if derived[0] == matched_by:
            unchanged.append(row)
            continue
        if apply:
            post(
                f"{api}/api/application-link",
                {
                    "messageId": message_id,
                    "applicationId": application_id,
                    "matchedBy": derived[0],
                    "confidence": derived[1],
                },
            )
        refreshed.append(row)
    return {"application": application_id, "links": len(links), "refreshed": refreshed,
            "unchanged": unchanged, "unproven": unproven}


# Which mail changes the pipeline, and to what. A status is only written when the
# message says one of these things plainly; anything else leaves the mail
# unresolved for a person, which is why `review` exists as a tier.
EVENTS: list[tuple[str, str, str]] = [
    (
        "rejected",
        # English ATS rejections state a decision; German ones often do not say
        # `leider` or `Absage` at all. A real rejection read "Nach intensiver
        # Rücksprache im Team haben wir uns allerdings entschieden, den Prozess
        # mit anderen Kandidatinnen fortzusetzen" and fell through to no event,
        # so the application stayed at interview. These phrases are the German
        # shape of the same decision; a generic "wir können nicht jede Bewerbung
        # berücksichtigen" footer is deliberately absent, because acknowledgements
        # carry it and would turn into rejections.
        r"leider|absage|abgelehnt|unfortunately|unsuccessful|not to proceed|rejected|other candidates"
        r"|ander(?:e|en|er) kandidat|ander(?:e|en|er) bewerber|ander(?:e|en) person entschieden"
        r"|nicht weiterverfolg|nicht fortzusetzen|nicht fortführen|nicht fortfuehren"
        r"|nicht geklappt|anderweitig besetzt|keine zusage|bedauerlicherweise"
        # Canonical's template states the decision without any word the list
        # above owns: "We regret to inform you that we shall not be progressing
        # your application further for this particular role." Two of those sat in
        # `applied` for a day on 2026-11-22 because the subject reads like good
        # news ("An update on your application") and the body matched nothing.
        r"|regret to inform|not be progressing|not progressing|not (?:be )?mov(?:ing|e) forward"
        r"|nicht berücksichtigen können|nicht beruecksichtigen koennen",
        "Rejected",
    ),
    ("interview", r"interview|vorstellungsgespr|kennenzulernen|einladung|invite|trial|warteliste|probearbeit", "Interview"),
    (
        "action",
        # "Unterlagen" alone is not a request: an acknowledgement says "wir haben
        # deine Unterlagen erhalten", and matching the noun filed it as a missing
        # document. The request is the verb around the noun.
        r"nachreichen|unterlagen (?:nach|ein)reichen|fehlende unterlagen|vollständige unterlagen"
        r"|unterlagen senden|senden sie uns|rückfrage|questionnaire|aufgabe"
        r"|please provide|please send|missing document",
        "Follow-up Required",
    ),
    (
        "received",
        # The German ATS wording is the subject line itself: "Deine Bewerbung als
        # Software Engineer" with no verb at all, which is why an acknowledgement
        # used to reach no event and stay in the queue. Order matters — this row
        # sits last, so `leider` (rejected) and `Einladung` (interview) win first.
        r"erhalten|received|eingang|thank you for your application|bewerbung ist bei uns"
        r"|deine bewerbung|bewerbung (?:als|bei)|thanks for applying|thank you for applying"
        r"|application (?:was )?(?:sent|submitted)",
        "Application Received",
    ),
]

# An ATS relay sends job alerts from the same address as application mail
# (`noreply@join.com`), so sender routing cannot separate them: the alert reaches
# the pipeline's queue and, with no linked application, used to create a
# `discovered` record for an employer that never received an application. The
# subject is where an alert says what it is.
ALERT_MARKERS = (
    "vollzeitstelle",
    "teilzeitstelle",
    "aushilfe",
    "stellenangebot",
    "stellenanzeige",
    "stellenvorschlag",
    "stellenmarkt",
    "jobangebot",
    "jobempfehlung",
    "job alert",
    "passende jobs",
    "jobs für dich",
    "diese jobs",
    "neue jobs",
    "new jobs",
    "recommended jobs",
    "job recommendation",
)


def job_alert(subject: str) -> str:
    """The marker that says a message is an alert, or "" when it is not one."""
    lowered = (subject or "").lower()
    return next((marker for marker in ALERT_MARKERS if marker in lowered), "")


# An acknowledgement often mentions the interview it might lead to: "Wenn wir
# weitere Fragen haben oder dich zu einem Vorstellungsgespräch einladen möchten".
# Counting that as an invite put a candidate at interview on the day they applied.
CONDITIONAL_INVITE = re.compile(
    r"(?:wenn|falls|sollten|möchten|ggf\.?|gegebenenfalls|eventuell)[^.]{0,140}"
    r"(?:vorstellungsgespr|kennenzulernen|einlad)"
)


# Acknowledgement templates describe the process the candidate may go through,
# and those clauses are the shape of an invitation without being one: Canonical
# writes "interviewers you meet along the way", other ATS copy promises
# "interview tips" or explains "the interview panel", and a calendar note states
# that a meeting exists without inviting anyone to it. On 2026-11-21 one of those
# sentences put a Canonical record at `interview` on the day it was applied to,
# which is why the interview rule reads text with these clauses removed.
INTERVIEW_BOILERPLATE = re.compile(
    # Canonical: "direct your questions to interviewers you meet along the way".
    r"interviewers? (?:you|that|who|we|will)\b[^.]{0,100}"
    # Canonical and Wolt: "interview tips", "tips for preparing for interviews".
    r"|interview (?:tips|preparation|experience|panel|feedback|journey|guides?)"
    r"|prepar(?:e|ing) for (?:your|the|an|our|any)? ?interviews?"
    # GitLab: "how Gitlab conducts interviews on a global scale".
    r"|how [^.]{0,40}conducts? interviews?"
    r"|questions? about (?:the|your) interview"
    # Sezzle: "as part of our initial screening".
    r"|(?:as )?part of (?:our|the) (?:initial )?screening"
    r"|(?:initial|our) screening (?:process|procedure)"
    r"|screening (?:prozess|verfahren|phase)"
    # Any calendar note that states a meeting exists without inviting anyone.
    r"|(?:calendar )?(?:invitation|message) (?:was|is) (?:generated|sent) automatically"
    # Celonis: "we will reach out if you are moved forward in the interview
    # journey" — a condition, not an invitation.
    r"|(?:if|when) (?:you are|you're|we) [^.]{0,50}(?:interview|screening)"
)


# The same shape exists on the rejection side, where a false decision is worse:
# `rejected` is terminal in EVENT_RANK, so no later correct event repairs it.
# Artefact's acknowledgement says "if you have not received a reply from us
# within 3 weeks, unfortunately your application has not been successful", and
# Anduril's says "or other candidates have experiences better aligned to the
# role, you may not hear from us right away". Both describe the process in the
# future, so the rule reads the text with those conditional clauses removed.
CONDITIONAL_REJECTION = re.compile(
    r"(?:if|when|falls|wenn|sollten)\b[^.]{0,200}"
    r"(?:unfortunately|regret to inform|not be progressing|other candidates"
    r"|not been successful|not successful)"
)


# An invitation is a verb, not a mention: "We would like to invite you to an
# interview on 3 December", "Wir laden dich herzlich zum Vorstellungsgespräch
# ein", "Ich würde dich gerne zu einem persönlichen Vorstellungsgespräch
# einladen". Canonical's acknowledgements describe the process instead — "at some
# stage you will have an interview", "we may finish the process with a panel
# interview" — and nineteen of those became invitations on 2026-12-03, so the
# interview decision now needs one of these clauses to fire at all.
INTERVIEW_INVITE = re.compile(
    r"invit(?:e|es|ed|ing)\s+(?:you|thee)\b[^.]{0,60}interview"
    r"|interview invitation|invitation to (?:an?\s+)?interview"
    r"|(?:schedule|arrange|confirm|book)\s+(?:an?\s+|your\s+)?interview"
    r"|(?:laden|ladet|lade)\b[^.]{0,90}(?:vorstellungsgespr|interview)[^.]{0,40}\bein\b"
    r"|vorstellungsgespr[^.]{0,50}einlad"
)

# A clause that contains `e.g.` never reaches its own end, because the
# abbreviation's full stop closes the match: Anduril's "if we're further along
# in the process (e.g., the job was posted 2+ weeks before you applied) or other
# candidates have experiences better aligned to the role" stayed a rejection.
ABBREVIATION = re.compile(r"\b(?:e\.g|i\.e|z\.b|d\.h)\.")


def detect_event(text: str) -> tuple[str, str] | None:
    lowered = text.lower()
    received = next((pattern for kind, pattern, _ in EVENTS if kind == "received"), "")
    conditional = bool(CONDITIONAL_INVITE.search(lowered) and re.search(received, lowered))
    # Boilerplate is removed only for the interview decision. The same sentences
    # still count as an acknowledgement, which is what they are.
    without_boilerplate = INTERVIEW_BOILERPLATE.sub(" ", lowered)
    # A rejection inside a conditional clause is the process, not a decision.
    normalized = ABBREVIATION.sub(lambda found: found.group(0).replace(".", ""), lowered)
    without_conditional = CONDITIONAL_REJECTION.sub(" ", normalized)
    for kind, pattern, label in EVENTS:
        if kind == "interview":
            if conditional or not INTERVIEW_INVITE.search(without_boilerplate):
                continue
            return kind, label
        if kind == "rejected":
            if not re.search(pattern, without_conditional):
                continue
            return kind, label
        if re.search(pattern, lowered):
            return kind, label
    return None


# A question needs an answer, not a status. This is the Eat Happy case: a real
# recruiter asked "Wäre es für Sie möglich, in Vollzeit zu arbeiten?" and the sync
# read it, found no lifecycle event, and resolved it — so the mail left the queue
# with no status, no next action, and nobody told. The phrases are the ones that
# ask the applicant about availability or interest; the ATS footer "Haben Sie
# Fragen? Kontaktieren Sie uns" asks nothing and stays noise, which is why this is
# a phrase list and not a search for a question mark.
QUESTION_SIGNALS = (
    r"w(?:ä|ae)re es (?:f(?:ü|ue)r sie )?m(?:ö|oe)glich|ist es m(?:ö|oe)glich"
    r"|h(?:ä|ae)tten sie (?:interesse|zeit)|haben sie (?:interesse|zeit)"
    r"|sind sie bereit|w(?:ä|ae)ren sie bereit|passt es ihnen|passt ihnen"
    r"|k(?:ö|oe)nnten sie|w(?:ü|ue)rden sie|ab wann|wann k(?:ö|oe)nnten sie"
    r"|would you be able|are you available|would you be available|are you interested"
    r"|can you start|could you start|when could you start"
)


def asks_question(text: str) -> bool:
    """Does this mail ask the applicant something a status cannot answer?

    Narrow on purpose: the cost of a false positive is a message parked in a
    person's queue, so only the phrases that expect a reply from us match.
    """
    return re.search(QUESTION_SIGNALS, (text or "").lower()) is not None


# A scheduling request is a class of its own: the mail states no decision on the
# application, it asks the applicant to choose a time. "Are you available" was
# already a question, but the shape real schedulers write is a link — "please let
# us know when you're available by selecting the online calendar link below"
# (Anduril, 2026-12-05) — which matched nothing, so the mail reached the resolver
# as "no provable event" and was closed with nobody told that an interview had
# been offered. Narrow on purpose, for the same reason as a question: a false
# positive parks a message in a person's queue.
AVAILABILITY_SIGNALS = (
    r"let us know[^.]{0,40}available"
    r"|availabilit(?:y|ies)\s*(?:link|calendar|window|request|form)"
    r"|(?:select|pick|choose|enter|share|send|provide)[^.]{0,60}availabilit"
    r"|when (?:are|would|will) you(?: be)? available"
    r"|(?:teilen|nennen|senden) sie uns[^.]{0,60}(?:verf(?:ü|ue)gbar|termin(?:vorschl|wunsch))"
    r"|wann (?:w(?:ä|ae)ren|sind) sie verf(?:ü|ue)gbar"
)


def availability_request(text: str) -> bool:
    """Does this mail ask the applicant to choose or state a time?"""
    return re.search(AVAILABILITY_SIGNALS, (text or "").lower()) is not None


def notify_question(company: str, subject: str) -> None:
    """Push a parked question to a phone, when a channel is configured.

    ntfy is the fleet's push server: one POST per topic, and the message waits in
    its cache until a client collects it. Configuration is environment, not a
    store path (`NTFY_URL`, `NTFY_TOPIC`, `NTFY_USER`, `NTFY_PASSWORD_FILE`), so
    a host with no push server sends nothing and the queue stays the only record.

    A push that fails must not fail the sync. The mail is already parked in a
    person's queue — the durable half — and a red unit would report a
    notification twice, which is not something a person can act on.
    """
    url = (os.environ.get("NTFY_URL") or "").rstrip("/")
    topic = os.environ.get("NTFY_TOPIC") or ""
    if not url or not topic:
        return
    request = urllib.request.Request(
        f"{url}/{topic}",
        data=f"{company}: {subject}".encode(),
        method="POST",
    )
    request.add_header("Title", f"Question from {company}"[:120])
    request.add_header("Tags", "email,question")
    user = os.environ.get("NTFY_USER") or ""
    path = os.environ.get("NTFY_PASSWORD_FILE") or ""
    if user and path:
        try:
            with open(path, encoding="utf-8") as handle:
                password = handle.read().strip()
        except OSError as exc:
            print(f"  push: cannot read the password file: {exc}")
            return
        token = base64.b64encode(f"{user}:{password}".encode()).decode()
        request.add_header("Authorization", f"Basic {token}")
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            print(f"  push: {company[:30]} -> {topic} ({response.status})")
    except (urllib.error.URLError, OSError) as exc:
        print(f"  push: {topic} refused: {exc}")


# How far along a message puts an application. The sync walks a mailbox's worth
# of mail per applicant in order, so without this an acknowledgement from
# September overwrote an interview from October: the queue is newest-first and
# the last write won. A status only moves forward, and `rejected` is terminal
# until a human says otherwise.
EVENT_RANK = {"received": 1, "action": 2, "interview": 3, "rejected": 4}
STAGE_RANK = {"scouted": 0, "lead": 0, "prep": 0, "parked": 0, "other": 1, "applied": 1, "screening": 2, "interview": 3, "rejected": 4}


def sync(api: str, apply: bool, limit: int, ledger_path: str, only: str = "") -> int:
    """Read the agent's ATS queue, write what the mail proves, close the mail.

    Writes are conservative by construction: one message, one unambiguous
    application, one plain statement. A message that matches two applications of
    the same employer is left open and recorded as ambiguous rather than
    guessing, because a wrong status is worse than a stale one.

    `only` narrows the run to one message id. A replay after a rule fix must not
    re-walk the queue and rewrite records the fix was not about, so the timer
    runs all of it and a correction runs one.

    A message that states a decision never discovers a record. The employer may
    be new, but the requisition it closed is one the pipeline never applied to:
    the row would invent an application, and its 0.6 `discovered` link then
    reads as evidence for that row. The Anduril stub began this way — a 2025
    rejection for "Software Engineer, Linux/NixOS" became the row the 2026
    receipt for a different role landed on.
    """
    queue = get(f"{api}/api/agent-queue?owner=agent:apps&lim={limit}") or []
    if only:
        queue = [row for row in queue if row.get("messageId") == only]
        if not queue:
            print(f"pipeline sync: {only} is not in the queue (resolve is a one-way close)")
            return 1
    if not queue:
        print("pipeline sync: nothing in the queue")
        return 0

    questions = 0
    availability = 0

    # Oldest first: the newest message is the one that decides the current status.
    queue.sort(key=lambda row: row.get("sentAt") or "")

    # Query parameters are camelCased by NpgsqlRest too, which cost a 404 to
    # learn: `?messageId=`, not `?message_id=`.
    catalogue = get(f"{api}/api/applications?lim=5000") or []
    phrases = [
        (row, company_key(row.get("company") or "")) for row in catalogue
    ]
    phrases = [(row, phrase) for row, phrase in phrases if phrase]

    written = ambiguous = unprovable = discovered = refused = alerts = closed = 0
    ledger = open(ledger_path, "a", encoding="utf-8")
    for item in queue:
        message_id = item.get("messageId")
        subject = item.get("subject") or ""
        applications = get(
            f"{api}/api/message-applications?messageId={urllib.parse.quote(message_id)}"
        ) or []

        # Bulk mail from a lifecycle sender: an alert proves nothing about an
        # application even when the body happens to mention an interview or a
        # phrase link already attached it to one. The subject is the message's
        # own account of what it is, and a subject that states an event is not an
        # alert whatever marker it carries ("… auf unser Stellenangebot … wurde
        # abgelehnt"). Closed here so the queue stops offering it, and before the
        # discovery rule can turn an employer that never saw an application into
        # a record.
        marker = job_alert(subject)
        if marker and detect_event(subject) is None:
            alerts += 1
            ledger.write(
                json.dumps(
                    {
                        "action": "job-alert" if apply else "job-alert (dry)",
                        "message_id": message_id,
                        "subject": subject,
                        "marker": marker,
                        "linked": [row["id"] for row in applications],
                    }
                )
                + "\n"
            )
            if apply:
                post(f"{api}/api/triage-resolve", {"messageId": message_id})
            continue

        # A link is only one way a message gets attributed: an ATS relay
        # (`noreply@join.com`) names the employer in the body, not the sender.
        # Read the message, and when exactly one application's name appears,
        # record the link that missed.
        if not applications:
            body = get(f"{api}/api/message-body?messageId={urllib.parse.quote(message_id)}") or [{}]
            body = body[0] or {}
            haystack = normalize(
                f"{body.get('sender') or ''} {subject} {body.get('bodyPlain') or ''}"
            )
            hits = [row for row, phrase in phrases if phrase in haystack]
            if len(hits) == 1:
                post(
                    f"{api}/api/application-link",
                    {
                        "messageId": message_id,
                        "applicationId": hits[0]["id"],
                        "matchedBy": "body",
                        "confidence": 0.8,
                    },
                )
                applications = hits

        # Still nothing: the mail names an employer the pipeline does not have.
        # That is the hub hydrating the tracker — a record with provenance, so the
        # interface shows the application instead of an empty queue.
        if not applications:
            recips = body.get("recipients") or item.get("recipients") or []
            if isinstance(recips, str):
                recips = [r.strip() for r in recips.split(",") if r.strip()]
            recips = [r.strip().lower() for r in recips if isinstance(r, str) and r.strip()]
            if len(recips) == 1 and (body.get("direction") == "outbound" or item.get("direction") == "outbound"):
                recruiter_email = recips[0]
                if apply:
                    slug = re.sub(r"[^a-z0-9]+", "-", normalize(recruiter_email)).strip("-")[:48] or "unknown"
                    app_id = f"discovered-{slug}"
                    post(
                        f"{api}/api/application-upsert",
                        {
                            "id": app_id,
                            "company": recruiter_email,
                            "role": "undiscovered",
                            "category": "other",
                            "language": "en",
                            "fit": None,
                            "stage": "prep",
                            "status": f"Outbound copy ({(item.get('sentAt') or '')[:10]})",
                            "nextAction": "confirm role and application",
                            "applyUrl": None,
                            "resumeUrl": None,
                            "coverLetterUrl": None,
                            "gmail": None,
                            "reviewFlag": False,
                            "notes": None,
                            "folderPath": None,
                            "messageId": message_id,
                            "recruiterEmail": recruiter_email,
                            "createdAt": item.get("sentAt"),
                            "updatedAt": item.get("sentAt"),
                            "origin": "discovered",
                        },
                    )
                    post(
                        f"{api}/api/application-link",
                        {
                            "messageId": message_id,
                            "applicationId": app_id,
                            "matchedBy": "recruiter_email",
                            "confidence": 0.8,
                        },
                    )
                    applications = [{"id": app_id, "stage": "prep", "company": recruiter_email}]
                discovered += 1
                ledger.write(
                    json.dumps(
                        {
                            "action": "discovered-prep" if apply else "would-discover-prep",
                            "message_id": message_id,
                            "recruiter_email": recruiter_email,
                            "application": applications[0]["id"] if apply else None,
                            "subject": subject,
                        }
                    )
                    + "\n"
                )
                if apply:
                    post(f"{api}/api/triage-resolve", {"messageId": message_id})
                continue
            employer = extract_employer(subject)
            if employer:
                stated = get(
                    f"{api}/api/message-body?messageId={urllib.parse.quote(message_id)}"
                ) or [{}]
                stated = detect_event(
                    f"{subject}\n{(stated[0] or {}).get('bodyPlain') or ''}"
                )
                if stated and stated[0] == "rejected":
                    refused += 1
                    ledger.write(
                        json.dumps(
                            {
                                "action": "decision-without-application" if apply
                                else "would-refuse-decision",
                                "message_id": message_id,
                                "company": employer,
                                "subject": subject,
                            }
                        )
                        + "\n"
                    )
                    if apply:
                        post(f"{api}/api/triage-resolve", {"messageId": message_id})
                    continue
                if apply:
                    applications = [discover(api, employer, item, "discovered")]
                discovered += 1
                ledger.write(
                    json.dumps(
                        {
                            "action": "discovered" if apply else "would-discover",
                            "message_id": message_id,
                            "company": employer,
                            "application": applications[0]["id"] if apply else None,
                            "subject": subject,
                        }
                    )
                    + "\n"
                )
                if not apply:
                    continue

        # Their pipeline keeps several records per employer (a role variant, a
        # re-application). Refusing every such message left 21 of 40 untouched,
        # so when the employer is the same record set the sync picks the role the
        # subject names, then the most recently touched one, and the ledger
        # carries the alternatives so a wrong choice is visible and correctable.
        alternatives: list[str] = []
        if len(applications) > 1:
            subject_words = normalize(subject)
            scored = []
            for candidate in applications:
                tokens = [
                    word
                    for word in normalize(candidate.get("role") or "").split()
                    if len(word) >= 4 and word not in ROLE_WORDS
                ]
                hits = sum(1 for token in tokens if token in subject_words)
                scored.append((hits, candidate.get("updated_at") or "", candidate))
            scored.sort(key=lambda row: (row[0], row[1]), reverse=True)
            applications = [scored[0][2]]
            alternatives = [row[2]["id"] for row in scored[1:]]

        if len(applications) != 1:
            ambiguous += 1
            ledger.write(
                json.dumps(
                    {
                        "action": "ambiguous" if applications else "unlinked",
                        "message_id": message_id,
                        "subject": subject,
                        "applications": [row["id"] for row in applications],
                    }
                )
                + "\n"
            )
            continue

        target = applications[0]

        # A discovered record is one row per employer and its role is literally
        # "undiscovered": a later message about a different role at the same
        # employer would attach its status to this application. avenit's
        # "Senior Generative AI Engineer" rejection landed on the IT
        # Systemadministrator record this way. Only the resolver, which knows
        # which message discovered the record, may move it.
        if (target.get("role") or "") == "undiscovered":
            ambiguous += 1
            ledger.write(
                json.dumps(
                    {
                        "action": "ambiguous-undiscovered",
                        "message_id": message_id,
                        "application": target["id"],
                        "subject": subject,
                    }
                )
                + "\n"
            )
            continue

        body = get(f"{api}/api/message-body?messageId={urllib.parse.quote(message_id)}") or [{}]
        text = f"{subject}\n{(body[0] or {}).get('bodyPlain') or ''}"
        event = detect_event(text)
        if event is None and availability_request(text):
            # No status is written: a scheduling request states nothing about
            # the application, and rewriting the row's status to itself is how
            # the question branch would have touched a record this class has no
            # evidence for. The class goes on the ledger and the mail parks in
            # the person's queue, which is the action it actually asks for.
            availability += 1
            ledger.write(
                json.dumps(
                    {
                        "action": "availability-to-human" if apply else "would-availability-to-human",
                        "message_id": message_id,
                        "application": target["id"],
                        "subject": subject,
                    }
                )
                + "\n"
            )
            if apply:
                post(
                    f"{api}/api/triage-upsert",
                    {
                        "messageId": message_id,
                        "classifier": "appflow-availability",
                        "tier": "review",
                        "owner": "human",
                        "reason": f"availability request: {subject[:80]}",
                        "confidence": 0.8,
                    },
                )
                notify_question(target["company"], subject)
            print(f"{'parked' if apply else 'would park'}  {target['company'][:30]:<30} availability request")
            continue

        if event is None and asks_question(text):
            # No status is provable, but the mail asks something only a person can
            # answer. Resolving it is how the Eat Happy question disappeared: the
            # row left the queue with nothing written and no one told. It moves to
            # the person's queue (`review`, owner `human`) instead — left
            # unresolved, so `/api/attention` keeps offering it — and the record
            # carries a next action so `task apps:list` shows it too.
            questions += 1
            ledger.write(
                json.dumps(
                    {
                        "action": "question-to-human" if apply else "would-question-to-human",
                        "message_id": message_id,
                        "application": target["id"],
                        "subject": subject,
                    }
                )
                + "\n"
            )
            if apply:
                post(
                    f"{api}/api/triage-upsert",
                    {
                        "messageId": message_id,
                        "classifier": "appflow-question",
                        "tier": "review",
                        "owner": "human",
                        "reason": f"question for a person: {subject[:80]}",
                        "confidence": 0.6,
                    },
                )
                post(
                    f"{api}/api/application-update",
                    {
                        "id": target["id"],
                        "status": target["status"],
                        "stage": target.get("stage") or "other",
                        "nextAction": "answer the question in this mail",
                        "role": "",
                    },
                )
            if apply:
                notify_question(target["company"], subject)
            print(f"{'parked' if apply else 'would park'}  {target['company'][:30]:<30} question for a person")
            continue

        if event is None:
            # ATS boilerplate ("please accept the privacy policy", "continue your
            # application") carries no status, and leaving it open fills the
            # plugin's queue with messages nobody can act on. The agent has done
            # the work by reading it; the ledger keeps what it read.
            unprovable += 1
            ledger.write(
                json.dumps({"action": "resolved-noise" if apply else "no-event", "message_id": message_id, "application": target["id"], "subject": subject})
                + "\n"
            )
            if apply:
                post(f"{api}/api/triage-resolve", {"messageId": message_id})
            continue

        kind, label = event
        if EVENT_RANK[kind] <= STAGE_RANK.get(target.get("stage") or "other", 1):
            # Read and understood, but the stage already covers it: an
            # acknowledgement that arrives after the application was logged moves
            # nothing. Leaving it open made the same mail reappear on every run
            # and re-enter the queue forever, so it is closed with the reason
            # written down instead.
            closed += 1
            ledger.write(
                json.dumps(
                    {
                        "action": "resolved-backwards" if apply else "skip-backwards",
                        "message_id": message_id,
                        "application": target["id"],
                        "stage": target.get("stage"),
                        "event": kind,
                        "subject": subject,
                    }
                )
                + "\n"
            )
            if apply:
                post(f"{api}/api/triage-resolve", {"messageId": message_id})
            continue

        sent = (item.get("sentAt") or "")[:10]
        status = f"{label} (email {sent or 'undated'})"
        next_action = {
            "rejected": "none",
            "interview": "reply and book the interview",
            "action": "send the documents they asked for",
            "received": "wait for their decision",
        }[kind]
        record = {
            "action": "apply" if apply else "would-apply",
            "message_id": message_id,
            "application": target["id"],
            "company": target["company"],
            "from": target["status"],
            "to": status,
            "stage": stage_of(status),
            "next_action": next_action,
            "subject": subject,
        }
        if alternatives:
            record["alternatives"] = alternatives
        if apply:
            post(
                f"{api}/api/application-update",
                {
                    "id": target["id"],
                    "status": status,
                    "stage": stage_of(status),
                    "nextAction": next_action,
                    "role": "",
                },
            )
            post(f"{api}/api/triage-resolve", {"messageId": message_id})
        ledger.write(json.dumps(record) + "\n")
        written += 1
        print(f"{'wrote' if apply else 'would write'}  {target['company'][:30]:<30} {target['status'][:28]:<28} -> {status}")

    ledger.close()

    print(
            f"pipeline sync: {written} {'updated' if apply else 'to update'}, {discovered} discovered,"
            f" {alerts} job alert(s) closed, {closed} already reflected in the stage,"
            f" {ambiguous} ambiguous or unnamed, {unprovable} with no provable event,"
            f" {refused} decision(s) with no application behind them,"
            f" {questions} question(s) and {availability} availability request(s) parked for a person (ledger: {ledger_path})"
        )
    return 0


# An ATS relay names the employer in the subject, not in the sender: the mail
# comes from `noreply@join.com` and says "Willkommen bei AmRest". These patterns
# are the whole of the discovery rule — a message that matches none of them is
# left for a person rather than turned into a record.
EMPLOYER_PATTERNS = [
    r"bewerbung (?:als [^\-–|,]{1,40}?\s)?bei ([A-ZÄÖÜ][\w&.\- ]{2,40})",
    r"deine bewerbung bei ([A-ZÄÖÜ][\w&.\- ]{2,40})",
    r"bewerbung bei ([A-ZÄÖÜ][\w&.\- ]{2,40})",
    r"willkommen bei ([A-ZÄÖÜ][\w&.\- ]{2,40})",
    r"gesetzt ihre bewerbung fort bei ([A-ZÄÖÜ][\w&.\- ]{2,40})",
    r"application (?:for [^\-–|,]{1,40}?\s)?(?:at|with) ([A-Z][\w&.\- ]{2,40})",
    r"your application (?:to|at) ([A-Z][\w&.\- ]{2,40})",
    r"welcome to ([A-Z][\w&.\- ]{2,40})",
    # The acknowledgement templates that name the employer after the verb.
    # "Thank you for applying at Vitruvi" had no pattern and stayed unattributed
    # even though the employer is right there in the subject.
    r"thank(?:s| you) for applying (?:at|to) ([A-Z][\w&.\- ]{2,40})",
    # Personio's own template is "<FirstName> x <Employer> // <Role>": the
    # employer sits before the separator, so every "Bewerbung … bei …" pattern
    # above misses it and the acknowledgement stays unattributed.
    r"^[^/]{1,40}? x ([^/]{2,40}?) //",
]


def extract_employer(subject: str) -> str:
    """The employer a message names, or "" when it does not name one."""
    for pattern in EMPLOYER_PATTERNS:
        match = re.search(pattern, subject or "", re.IGNORECASE)
        if not match:
            continue
        candidate = re.split(r"[\-–|!,(]", match.group(1))[0].strip(" .")
        words = normalize(candidate).split()
        if len(candidate) < 3 or not words:
            continue
        if all(word in ROLE_WORDS or word in LEGAL_SUFFIXES for word in words):
            continue
        return candidate
    return ""


def discover(api: str, company: str, message: dict, origin: str) -> dict:
    """Create (or refresh) the pipeline record the mail just revealed."""
    slug = re.sub(r"[^a-z0-9]+", "-", normalize(company)).strip("-")[:48] or "unknown"
    record = {
        "id": f"discovered-{slug}",
        "company": company,
        "role": "",
        "category": "other",
        "language": "en",
        "fit": None,
        "status": f"Discovered from mail ({((message.get('sentAt') or '')[:10])})",
        "stage": "applied",
        "next_action": "confirm and record the application",
        "messageId": message.get("messageId"),
        "createdAt": message.get("sentAt"),
        "updatedAt": message.get("sentAt"),
        "origin": "discovered",
    }
    post(
        f"{api}/api/application-upsert",
        {
            "id": record["id"],
            "company": record["company"],
            # The workflow's schema requires role and category; "undiscovered"
            # says plainly that the mail did not tell us which role it was.
            "role": "undiscovered",
            "category": "other",
            "language": "en",
            "fit": None,
            "status": record["status"],
            "stage": record["stage"],
            "nextAction": record["next_action"],
            "applyUrl": None,
            "coverLetterUrl": None,
            "resumeUrl": None,
            "gmail": None,
            "reviewFlag": "discovered",
            "notes": f"Found by the mail hub from: {message.get('subject') or ''}",
            "folderPath": None,
            "messageId": record["messageId"],
            "recruiterEmail": None,
            "createdAt": record["createdAt"],
            "updatedAt": record["updatedAt"],
            "origin": "discovered",
        },
    )
    post(
        f"{api}/api/application-link",
        {
            "messageId": record["messageId"],
            "applicationId": record["id"],
            "matchedBy": "discovered",
            "confidence": 0.6,
        },
    )
    return record


def export_json(api: str, destination: str) -> int:
    """Write `applications.json` from the database: the export half of the sunset.

    The workflow repo keeps a committed copy for its Typst build and its history,
    so the shape has to stay exactly what it reads today, snake_case and all.
    """
    rows = get(f"{api}/api/applications-export") or []
    records = []
    for row in rows:
        records.append(
            {
                "id": row.get("id"),
                "company": row.get("company"),
                "role": row.get("role"),
                "category": row.get("category"),
                "language": row.get("language"),
                "fit": row.get("fit"),
                "status": row.get("status"),
                "next_action": row.get("nextAction") or "",
                "apply_url": row.get("applyUrl") or "",
                "cover_letter_url": row.get("coverLetterUrl") or "",
                "resume_url": row.get("resumeUrl") or "",
                "gmail": row.get("gmail") or "",
                "review_flag": row.get("reviewFlag") or "",
                "notes": row.get("notes") or "",
                "folder_path": row.get("folderPath") or "",
                "message_id": row.get("messageId") or "",
                "recruiter_email": row.get("recruiterEmail") or "",
                "created_at": row.get("createdAt"),
                "updated_at": row.get("updatedAt"),
            }
        )

    text = json.dumps(records, indent=2, ensure_ascii=False) + "\n"
    if destination == "-":
        sys.stdout.write(text)
    else:
        with open(destination, "w", encoding="utf-8") as handle:
            handle.write(text)
        print(f"exported {len(records)} applications to {destination}")
    return 0


def report(api: str, as_json: bool = False) -> None:
    pipeline = get(f"{api}/api/application-pipeline") or []
    total = sum(row.get("applications") or 0 for row in pipeline)
    attention = get(f"{api}/api/application-attention?lim=10") or []
    if as_json:
        print(
            json.dumps(
                {
                    "applications": total,
                    "stages": [
                        {
                            "stage": row.get("stage"),
                            "count": row.get("applications"),
                            "withNextAction": row.get("withNextAction", 0),
                        }
                        for row in pipeline
                    ],
                    "open_mail": len(attention),
                },
                ensure_ascii=False,
            )
        )
        return
    print(f"applications: {total}")
    for row in pipeline:
        print(f"  {row['stage']:<10} {row['applications']:>4}  (next action: {row.get('withNextAction', 0)})")
    print(f"open mail on an application: {len(attention)} (showing 10)")
    for row in attention[:10]:
        print(f"  {row['stage']:<10} {row['company'][:34]:<34} {row['subject'][:48]}")


# A draft needs a From: himalaya takes the SMTP envelope sender from that header
# and refuses to send without it, so a draft saved without one can never be sent
# as-is. Which address is a property of the mailbox, not of the letter.
SENDER = os.environ.get("APPFLOW_SENDER", "Matt Ji <matt@bountystash.com>")

# A subject is the only part of a letter that can be defaulted safely: the body
# is prose a person signed, so it is always an input, never a template.
DRAFT_SUBJECTS = {
    "de": "Bewerbung – {role} bei {company}",
    "en": "Application – {role} at {company}",
}


def draft_message(
    application: dict, body: str, to: str, attachments: list[str], subject: str = ""
) -> EmailMessage:
    language = (application.get("language") or "en").strip().lower()
    template = DRAFT_SUBJECTS["de"] if language.startswith(("de", "ger")) else DRAFT_SUBJECTS["en"]
    message = EmailMessage()
    message["From"] = SENDER
    # A reply keeps the thread's subject; only a fresh application gets the
    # generated one, because a reply that starts a new thread reads as bulk.
    message["Subject"] = subject or template.format(
        role=application.get("role") or "—", company=application.get("company") or "—"
    )
    if to:
        message["To"] = to
    message["Date"] = formatdate(localtime=True)
    message["Message-ID"] = make_msgid()
    message.set_content(body)
    for path in attachments:
        with open(path, "rb") as handle:
            data = handle.read()
        name = os.path.basename(path)
        maintype, subtype = ("application", "pdf") if name.lower().endswith(".pdf") else (
            "application",
            "octet-stream",
        )
        message.add_attachment(data, maintype=maintype, subtype=subtype, filename=name)
    return message


def save_draft(
    api: str,
    himalaya_config: str,
    mailbox: str,
    application_id: str,
    body_path: str,
    to: str,
    attachments: list[str],
    dry_run: bool,
    subject: str = "",
) -> dict:
    rows = get(f"{api}/api/application-get?id={urllib.parse.quote(application_id)}") or []
    if not rows:
        raise RuntimeError(f"no application {application_id}")
    application = rows[0]
    body = sys.stdin.read() if body_path == "-" else open(body_path, encoding="utf-8").read()
    recipient = to or application.get("recruiterEmail") or application.get("gmail") or ""
    message = draft_message(application, body, recipient, attachments, subject)
    raw = message.as_string()
    result = {
        "application": application_id,
        "mailbox": mailbox,
        "subject": message["Subject"],
        "to": message.get("To", ""),
        "attachments": [os.path.basename(path) for path in attachments],
        "bytes": len(raw.encode()),
        "saved": False,
    }
    if dry_run:
        return result
    cmd = ["himalaya", "-c", himalaya_config, "message", "add", "-m", mailbox, "-f", "draft"]
    proc = subprocess.run(cmd, input=raw, capture_output=True, text=True, timeout=120)
    if proc.returncode != 0:
        raise RuntimeError(f"himalaya message add failed: {(proc.stderr or proc.stdout).strip()[:300]}")
    result["saved"] = True
    return result


def list_drafts(himalaya_config: str, mailbox: str, limit: int) -> list[dict]:
    cmd = [
        "himalaya", "-c", himalaya_config, "--json", "envelope", "list",
        "-m", mailbox, "-s", str(limit),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if proc.returncode != 0:
        raise RuntimeError(f"himalaya envelope list failed: {(proc.stderr or proc.stdout).strip()[:300]}")
    # himalaya answers `{"queued": n, "envelopes": […]}` when --json is set, not
    # a bare array: reading it as one is an AttributeError, not an empty folder.
    payload = json.loads(proc.stdout or "{}")
    rows = payload.get("envelopes") if isinstance(payload, dict) else payload
    drafts = []
    for row in rows or []:
        drafts.append(
            {
                "id": row.get("id"),
                "subject": row.get("subject") or "",
                "date": row.get("date") or "",
                "flags": row.get("flags") or [],
                "has_attachment": row.get("has-attachment"),
            }
        )
    return drafts


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--api", default=os.environ.get("EMAIL_ARCHIVE_API", "http://127.0.0.1:8080"))
    parser.add_argument("--write-api", default=os.environ.get("APPS_WRITE_API", "http://127.0.0.1:8462"),
                        help="with --update: the board's write front — reads stay on --api")
    parser.add_argument("--file", default="", help="applications.json, or - for stdin")
    parser.add_argument("--link", action="store_true", help="match archived mail to applications")
    parser.add_argument("--link-limit", type=int, default=3000, help="messages considered when linking")
    parser.add_argument("--relink", default="", metavar="ID",
                        help="re-derive the links one row already carries (dry; --apply writes)")
    parser.add_argument("--export", default="", help="write applications.json from the database (- for stdout)")
    parser.add_argument("--report", action="store_true")
    parser.add_argument("--sync", action="store_true", help="write status from the ATS mail queue")
    parser.add_argument("--only", default="", help="with --sync: one message id, for a replay after a rule fix")
    parser.add_argument(
        "--apply",
        action="store_true",
        help="with --sync or --link: write the changes (default is a dry run)",
    )
    parser.add_argument("--sync-limit", type=int, default=50)
    parser.add_argument(
        "--ledger",
        default=os.path.expanduser("~/.local/state/email-archive/apps-sync.jsonl"),
    )
    parser.add_argument("--update", default="", help="application id whose status changes")
    parser.add_argument("--expect-stage", default="",
                        help="with --update: refuse unless the row is in this stage")
    parser.add_argument("--if-status", default="",
                        help="with --update: refuse unless sha256(status)[:12] matches")
    parser.add_argument("--force", action="store_true",
                        help="with --update: skip the expectation and the run ceiling")
    parser.add_argument("--status", default="", help="with --update: the new status text")
    parser.add_argument("--next", default="", help="with --update: the next action")
    parser.add_argument("--role", default="",
                        help="with --update: the role; empty keeps the current one")
    parser.add_argument("--draft", default="", help="application id to draft a reply for")
    parser.add_argument("--body", default="-", help="draft body file, or - for stdin")
    parser.add_argument("--to", default="", help="recipient; defaults to the record's recruiter or gmail")
    parser.add_argument("--attach", action="append", default=[], help="file to attach (repeatable)")
    parser.add_argument("--drafts", action="store_true", help="list the mailbox's drafts")
    parser.add_argument(
        "--subject",
        default="",
        help="with --draft: the thread's subject; empty generates one from the record",
    )
    parser.add_argument(
        "--himalaya-config",
        default=os.path.expanduser("~/.config/himalaya/config.toml"),
        help="himalaya config; the account password lives there as a command",
    )
    parser.add_argument("--draft-mailbox", default="Drafts")
    parser.add_argument(
        "--json",
        action="store_true",
        help="structured output; pipe through `toon -e` for an agent",
    )
    args = parser.parse_args()

    api = args.api.rstrip("/")

    if args.file:
        raw = sys.stdin.read() if args.file == "-" else open(args.file, encoding="utf-8").read()
        records = json.loads(raw)
        if not isinstance(records, list):
            print("applications: the source is not a JSON array", file=sys.stderr)
            return 2
        print(f"imported {upsert(api, records)} of {len(records)} records")

    if args.link:
        linked, by_id, ambiguous, no_event, by_recipient, recipient_skipped = link(api, args.link_limit, args.apply)
        verb = "wrote" if args.apply else "would write"
        print(
            f"links: {verb} {linked} from one unambiguous company phrase on an employment mail, "
            f"{by_id} from a record's own message id and {by_recipient} from an exact recipient " \
            f"({recipient_skipped} already carried the pair); skipped {ambiguous} with no unique "
            f"match and {no_event} that state no employment event"
            + ("" if args.apply else " (dry run: pass --apply to write)")
        )

    if args.relink:
        outcome = relink(api, args.relink, args.apply)
        if args.json:
            print(json.dumps(outcome, ensure_ascii=False))
        elif outcome.get("error"):
            print(f"appflow-sync: --relink {args.relink} — {outcome['error']}", file=sys.stderr)
            return 2
        else:
            verb = "wrote" if args.apply else "would write"
            print(f"relink {args.relink}: {outcome['links']} link(s)")
            for row in outcome["refreshed"]:
                print(f"  {verb}  {row['messageId']}  matched_by={row['matchedBy']} "
                      f"confidence={row['confidence']} (was {row['was'] or 'nothing'})")
            for row in outcome["unchanged"]:
                print(f"  holds   {row['messageId']}  matched_by={row['matchedBy']}")
            for row in outcome["unproven"]:
                print(f"  unproven  {row['messageId']}  matched_by={row['was'] or 'nothing'} — "
                      f"no rule justifies it: task apps:unlink -- {row['messageId']} {args.relink}")
            if outcome["refreshed"] and not args.apply:
                print("(dry run: pass --apply to write)")

    if args.export:
        export_json(api, args.export)

    if args.sync:
        os.makedirs(os.path.dirname(args.ledger), exist_ok=True)
        sync(api, args.apply, args.sync_limit, args.ledger, args.only)

    if args.report:
        report(api, args.json)

    if args.update:
        if not args.status:
            print("appflow-sync: --update needs --status", file=sys.stderr)
            return 2
        refusal = guard_write(api, args.update, args.expect_stage, args.if_status, args.force)
        if refusal:
            return refusal
        stage = stage_of(args.status)
        result = post(
            f"{args.write_api}/api/application-update",
            {
                "id": args.update,
                "status": args.status,
                "stage": stage,
                "nextAction": args.next,
                "role": args.role,
            },
            bearer=os.environ.get("APPS_WRITE_BEARER", ""),
        )
        # Extra JSON keys are ignored server-side, so a stale endpoint answers
        # 200 and writes nothing: a role the response does not carry is a
        # failed write, not a silent one.
        if args.role:
            written = (result[0] if isinstance(result, list) and result else result) or {}
            got = written.get("role") or "" if isinstance(written, dict) else ""
            if got != args.role:
                print(
                    f"appflow-sync: the status write landed but role did not "
                    f"(response carries '{got or 'nothing'}') — the endpoint predates role "
                    "support; delphi needs a rebuild past the application-update change",
                    file=sys.stderr,
                )
                return 3
        record_write(os.environ.get("APPS_DB_WRITE_LOG") or WRITE_LOG, args.update)
        if args.json:
            print(json.dumps({"id": args.update, "status": args.status, "stage": stage, "role": args.role}))
        else:
            print(f"{args.update}  stage={stage}  status={args.status}")

    if args.draft:
        result = save_draft(
            api,
            args.himalaya_config,
            args.draft_mailbox,
            args.draft,
            args.body,
            args.to,
            args.attach,
            dry_run=not args.apply,
            subject=args.subject,
        )
        if args.json:
            print(json.dumps(result, ensure_ascii=False))
        else:
            state = "saved" if result["saved"] else "would save"
            attachments = ", ".join(result["attachments"]) or "no attachment"
            print(
                f"{state} draft  {result['application']}\n"
                f"  mailbox  {result['mailbox']}\n"
                f"  to       {result['to'] or '(no recipient)'}\n"
                f"  subject  {result['subject']}\n"
                f"  attached {attachments}"
            )

    if args.drafts:
        drafts = list_drafts(args.himalaya_config, args.draft_mailbox, 20)
        if args.json:
            print(json.dumps(drafts, ensure_ascii=False))
        else:
            print(f"{len(drafts)} draft(s) in {args.draft_mailbox}")
            for row in drafts:
                print(f"  {(row['date'] or '')[:10]:<10} {row['subject'][:70]}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
