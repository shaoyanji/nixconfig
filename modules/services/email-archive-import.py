#!/usr/bin/env python3
"""Fill the email archive from the live mailbox.

Envelopes come from himalaya — the same account and IMAP path the mail agent on
this host already uses — and every new message is posted to the loopback
NpgsqlRest API, which owns the schema. The endpoint upserts on message_id, so a
re-run is safe: a second pass updates rows instead of duplicating them.

Nothing here reads the database directly, so the importer needs no database
credential. It does need himalaya's config (which carries the account password
as a command) and write access to the attachment tree.

Backfill is bounded per run rather than by a watermark: the newest `--limit`
messages not yet in the archive are imported, then the run stops. Successive
runs therefore walk further back through the mailbox until it is exhausted,
without a state file to drift or a timestamp to trust. How far back a run may
then look is derived from the archive size (`--max-pages 0`), because a fixed
window stops finding new mail the moment the archive fills it — and reports
success while doing so. Ran with no flags, one run makes progress.
"""

import argparse
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

from email.utils import parseaddr

LOG_PREFIX = "email-archive-import"

# A call that fails silently is worth another try, not the whole hour. The
# ladder has to outlast the hiccup, not the call: on 2026-11-30 a run took the
# silent exit at 22:05:25 and the next page call failed at 22:06:51 (86 s), and
# an earlier one spanned 16:04:13 to 16:09:36 — five and ten seconds bought
# nothing there. Three attempts over ~3 min still fit the unit's 45-minute
# start timeout. See `Importer.himalaya`.
RETRY_DELAY_SECONDS = 60


def log(message):
    print(f"{LOG_PREFIX}: {message}", flush=True)


class Importer:
    def __init__(self, args):
        self.args = args
        # message_id -> archived body length, so a run can both skip what is
        # already there and find the rows an older run stored without text.
        self.known = {}
        # The addresses this mailbox sends from, learned from its own sent
        # rows: a message whose From is one of them is outbound, not inbound.
        self.own_addresses = set()
        self.label_count = 0
        self.imported = 0
        self.refilled = 0
        # Known rows a refill re-read and could not give text: counted apart so a
        # run never reports a repair the archive did not get.
        self.still_empty = 0
        self.converted = 0
        self.skipped = 0
        self.failed = 0

    # -- himalaya ---------------------------------------------------------

    def himalaya(self, argv, timeout, attempts=1):
        cmd = ["himalaya", "-c", self.args.himalaya_config, "--json"]
        if self.args.account:
            cmd += ["-a", self.args.account]
        # `--json` is a global flag; the subcommand and its arguments follow.
        # himalaya reports a transient IMAP error as exit 1 with an empty stderr,
        # so a single unanswered page used to abort the run and red the unit: five
        # envelope-list exits did exactly that on 2026-11-30, after every earlier
        # run in the month had been clean. One page of a multi-page scan is not an
        # outage — retry the call, and only a call that keeps failing ends the run
        # as before.
        attempt = 1
        while True:
            try:
                proc = subprocess.run(
                    cmd + argv, capture_output=True, text=True, timeout=timeout
                )
            except subprocess.TimeoutExpired:
                # A hang is the same hiccup seen from the other side: the call
                # never answered. It used to escape this ladder entirely —
                # `envelopes` is not wrapped in a try — so one stuck page redded
                # the unit with a traceback instead of costing a retry.
                failure = f"timed out after {timeout}s"
            else:
                if proc.returncode == 0:
                    break
                # `--json` moves the error to stdout: himalaya answers exit 1 with
                # `{"error": "..."}` and an empty stderr, so logging stderr alone
                # printed `exited 1:` with nothing after the colon on every
                # 2026-11-30 failure and the journal never named the cause.
                detail = (proc.stderr.strip() or proc.stdout.strip())[:300]
                failure = f"exited {proc.returncode}" + (f": {detail}" if detail else "")
            if attempt >= attempts:
                raise RuntimeError(f"himalaya {' '.join(argv[:2])} {failure}")
            log(
                f"himalaya {' '.join(argv[:2])} {failure}, "
                f"retry {attempt}/{attempts - 1}"
            )
            time.sleep(RETRY_DELAY_SECONDS * attempt)
            attempt += 1
        try:
            return json.loads(proc.stdout)
        except json.JSONDecodeError as exc:
            raise RuntimeError(
                f"himalaya {' '.join(argv[:2])} returned non-JSON output: {exc}"
            )

    def envelopes(self, page):
        doc = self.himalaya(
            [
                "envelope",
                "list",
                "-m",
                self.args.mailbox,
                "-p",
                str(page),
                "-s",
                str(self.args.page_size),
            ],
            timeout=300,
            attempts=3,
        )
        return doc.get("envelopes") or []

    def message(self, message_id):
        # The same silent exit lands on a read — `himalaya message read exited 1:`
        # at 22:05:25 and 16:04:13 on 2026-11-30 — and a read that never retried
        # dropped that message into `failed` until a later run happened to walk
        # its page again.
        return self.himalaya(
            ["message", "read", "-m", self.args.mailbox, message_id],
            timeout=300,
            attempts=3,
        )

    # -- api --------------------------------------------------------------

    def api_get(self, path):
        url = f"{self.args.api}{path}"
        with urllib.request.urlopen(url, timeout=60) as response:
            return json.load(response)

    def api_post(self, payload):
        body = json.dumps(payload).encode()
        request = urllib.request.Request(
            f"{self.args.api}/api/add-email",
            data=body,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(request, timeout=120) as response:
            return json.load(response)

    def load_known(self):
        # Every archived id, not just as many as one scan could reach. A `known`
        # set clipped at the scan window is what made the importer stop for good
        # once the archive filled it: at the old defaults the window was 20x100,
        # so from 2000 archived messages on, every run found only known mail and
        # reported success. Measured on delphi: a run with `--limit 5000` stopped
        # at 700 new, at the window edge, while the INBOX held 6397.
        limit = self.args.known_limit
        try:
            rows = self.api_get(f"/api/list-emails?lim={limit}")
        except (urllib.error.URLError, json.JSONDecodeError) as exc:
            raise RuntimeError(f"list-emails failed ({exc}); is the API up?")
        self.known = {
            row.get("messageId"): (row.get("bodyLength") or 0)
            for row in rows
            if row.get("messageId")
        }
        wanted = self.args.label or self.args.mailbox
        self.label_count = 0
        self.own_addresses = set()
        for row in rows:
            labels = self.labels_of(row)
            if wanted in labels:
                self.label_count += 1
            if "sent" in labels:
                sender = parseaddr(row.get("sender") or "")[1].lower()
                if sender:
                    self.own_addresses.add(sender)
        empty = sum(1 for length in self.known.values() if not length)
        log(
            f"archive holds {len(self.known)} known message ids ({empty} with no text); "
            f"{self.label_count} carry label {wanted}; "
            f"{len(self.own_addresses)} addresses this mailbox sends from"
        )

    # -- mapping ----------------------------------------------------------

    @staticmethod
    def address(entry):
        if not entry:
            return ""
        name, email = (entry.get("name") or "").strip(), (entry.get("email") or "").strip()
        if name and email:
            return f"{name} <{email}>"
        return email or name

    @staticmethod
    def labels_of(row):
        # `list-emails` returns labels as a JSON array; the write endpoint takes
        # the comma-separated string, and an older client may send that shape.
        labels = row.get("labels") or []
        if isinstance(labels, str):
            labels = [part for part in labels.split(",") if part]
        return labels

    def labels_for(self, sender):
        """The archive labels for a newly imported message.

        The source folder is a label. A copy of this mailbox's own outbound is
        also `sent`: the relay writes no Gmail Sent copy, so a relay-sent reply
        arrives in the inbox, and without the label thread-context cannot see
        that it went out and the triage queue keeps it as mail to answer.
        """
        source = self.args.label or self.args.mailbox
        labels = [source] if source else []
        own = parseaddr(sender or "")[1].lower()
        if own and own in self.own_addresses and "sent" not in labels:
            labels.append("sent")
        return ",".join(labels)

    @staticmethod
    def part_body(parts, index, key):
        if not isinstance(index, int) or not 0 <= index < len(parts):
            return ""
        value = (parts[index].get("body") or {}).get(key)
        return value.strip() if isinstance(value, str) else ""

    def convert_html(self, html):
        """HTML to text through the html2markdown binary.

        A message whose only body part is text/html is the majority of bulk
        mail, and dropping it is what left an archive that could not find the
        message it had just stored.
        """
        try:
            proc = subprocess.run(
                [self.args.html2markdown],
                input=html,
                capture_output=True,
                text=True,
                timeout=120,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            log(f"html2markdown failed: {exc}")
            return ""
        if proc.returncode != 0:
            log(f"html2markdown exited {proc.returncode}: {proc.stderr.strip()[:200]}")
            return ""
        return proc.stdout.strip()

    def body(self, message):
        """The message text, converted from HTML when there is no text part."""
        parts = message.get("parts") or []
        texts = [
            text
            for text in (
                self.part_body(parts, index, "Text")
                for index in message.get("text_body") or []
            )
            if text
        ]
        if texts:
            return "\n\n".join(texts)
        htmls = [
            html
            for html in (
                self.part_body(parts, index, "Html")
                for index in message.get("html_body") or []
            )
            if html
        ]
        if not htmls:
            return ""
        converted = self.convert_html("\n".join(htmls))
        if converted:
            self.converted += 1
        return converted

    def attachments_dir(self, message_id):
        digest = hashlib.sha256(message_id.encode()).hexdigest()[:16]
        return os.path.join(self.args.attachments, digest)

    def fetch_attachments(self, envelope_id, message_id):
        target = self.attachments_dir(message_id)
        if os.path.isdir(target) and os.listdir(target):
            # Content-addressed by message id, and himalaya suffixes a name
            # collision instead of overwriting, so a re-download would duplicate
            # files. The directory existing is the record that it is done.
            return target
        os.makedirs(target, mode=0o750, exist_ok=True)
        try:
            proc = subprocess.run(
                [
                    "himalaya",
                    "-c",
                    self.args.himalaya_config,
                    "attachment",
                    "download",
                    # himalaya's own id, not the RFC Message-ID: the CLI answers
                    # a Message-ID with "no such message" and an empty stderr.
                    envelope_id,
                    "-m",
                    self.args.mailbox,
                    "-d",
                    target,
                ],
                capture_output=True,
                text=True,
                timeout=600,
            )
        except subprocess.TimeoutExpired:
            proc = None
        if proc is None or proc.returncode != 0 or not os.listdir(target):
            detail = "timed out" if proc is None else (proc.stderr.strip()[:200] or "no files")
            log(f"attachments for {message_id} not fetched ({detail})")
            shutil.rmtree(target, ignore_errors=True)
            return ""
        # The API runs as its own user and mirrors this tree, so hand the files
        # over in the same shape the upload handler would have left them.
        if os.geteuid() == 0:
            parent = os.stat(self.args.attachments)
            for root, dirs, files in os.walk(target):
                for name in dirs + files:
                    os.chown(os.path.join(root, name), parent.st_uid, parent.st_gid)
            os.chown(target, parent.st_uid, parent.st_gid)
        return target

    def row(self, envelope, message):
        message_id = envelope.get("message-id")
        body = self.body(message)
        # `message read` reports attachment part ids, but `attachment download`
        # rejects them ("No attachment with id 3") — asking for every attachment
        # is both what the archive wants and the shape the CLI actually accepts.
        attachment_path = (
            self.fetch_attachments(envelope.get("id"), message_id)
            if message.get("attachments")
            else ""
        )
        reply_to = envelope.get("in-reply-to") or []
        sender = self.address((envelope.get("from") or [{}])[0])
        return {
            "messageId": message_id,
            # The parent message id is the nearest thing the archive has to a
            # thread: Gmail's own thread id is not an IMAP header.
            "threadId": reply_to[0] if reply_to else "",
            "sender": sender,
            "recipients": ",".join(
                entry.get("email") or ""
                for entry in (envelope.get("to") or [])
                if entry.get("email")
            ),
            "subject": envelope.get("subject") or "",
            "sentAt": envelope.get("date") or "",
            # The source folder is a real Gmail label, and a copy of the
            # mailbox's own outbound adds `sent`; IMAP flags are not labels.
            "labels": self.labels_for(sender),
            "bodyPlain": body,
            "attachmentPath": attachment_path,
        }

    # -- run --------------------------------------------------------------

    def pages_for(self, known: int) -> int:
        """Envelope pages needed to reach past the archive.

        The frontier sits `known` messages back from the newest, and a run reads
        up to `limit` new ones beyond it. Two extra pages cover the messages that
        arrived since the last run and pushed the frontier down.
        """
        return max(1, math.ceil((known + self.args.limit) / self.args.page_size) + 2)

    def run(self):
        self.load_known()
        pages = self.args.max_pages or self.pages_for(self.label_count)
        if pages * self.args.page_size <= self.label_count:
            # A window shorter than the archive stops before the frontier, so
            # every run re-reads mail it already holds and reports success.
            # Measured on delphi 2026-11-26: `--max-pages 20` over 3,516
            # archived messages read the same 2,000 known envelopes hourly for
            # days while the INBOX held 7,555, and the only signal was the
            # warning at the end of the run. The derived window is the floor,
            # not a suggestion: an archive that outgrows a fixed window is
            # exactly the case `pages_for` exists for.
            widened = self.pages_for(self.label_count)
            log(
                f"window {pages} x {self.args.page_size} cannot reach past "
                f"{self.label_count} archived messages for this label; widening to {widened} pages"
            )
            pages = widened
        start = max(1, self.args.start_page)
        scanned = 0
        stopped_at = None
        for page in range(start, start + pages):
            envelopes = self.envelopes(page)
            if not envelopes:
                break
            for envelope in envelopes:
                if self.imported >= self.args.limit:
                    break
                message_id = envelope.get("message-id")
                if not message_id:
                    self.skipped += 1
                    continue
                archived = self.known.get(message_id)
                refilling = archived == 0 and message_id in self.known
                if message_id in self.known and not (self.args.refill and refilling):
                    self.skipped += 1
                    continue
                scanned += 1
                if self.args.dry_run:
                    log(f"would import {message_id}")
                    self.imported += 1
                    continue
                try:
                    payload = self.row(envelope, self.message(envelope.get("id")))
                    self.api_post(payload)
                except (RuntimeError, urllib.error.URLError, subprocess.TimeoutExpired) as exc:
                    self.failed += 1
                    log(f"failed {message_id}: {exc}")
                    continue
                body_length = len(payload.get("bodyPlain") or "")
                self.known[message_id] = body_length or 1
                if not refilling:
                    self.imported += 1
                elif body_length:
                    self.refilled += 1
                else:
                    # Re-read, still no text: the row is not repaired. Counting it
                    # as a refill would let a refill-only run exit 0 having fixed
                    # nothing.
                    self.still_empty += 1
            if self.imported >= self.args.limit:
                stopped_at = page
                break
        log(
            f"imported {self.imported}, refilled {self.refilled}, "
            f"still empty {self.still_empty}, "
            f"html-converted {self.converted}, already archived {self.skipped}, "
            f"failed {self.failed}, newly seen {scanned}, pages {pages} "
            f"from {start}"
        )
        # A backfill deeper than one run's limit needs somewhere to resume, and
        # a page number is cheaper to trust than a state file: the mailbox is
        # ordered, and one page of overlap costs less than a hole.
        if stopped_at is not None and self.imported >= self.args.limit:
            log(
                f"stopped at page {stopped_at} on --limit {self.args.limit}; "
                f"resume with --start-page {max(1, stopped_at - 1)}"
            )
        # A single failed read is a read, not an outage: himalaya exits 1 on a
        # transient IMAP error, the next hour's run archives that message fine,
        # and the run around it already stored the other 199. Measured on delphi
        # 2026-11-29 22:07: a 200-message sent batch logged `failed 1` and exited
        # 1, the unit went red, the sentinel degraded the host and gatus paged —
        # about one message, while the archive advanced normally. Only a run that
        # archived nothing is a service failure; the failed ids stay in the
        # summary line either way.
        if self.failed and not (self.imported or self.refilled):
            return 1
        return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--api", required=True, help="loopback NpgsqlRest base URL")
    parser.add_argument("--himalaya-config", required=True)
    parser.add_argument("--account", default="", help="himalaya account; empty = default")
    parser.add_argument("--mailbox", default="inbox")
    parser.add_argument("--label", default="", help="archive label; empty uses the mailbox name")
    parser.add_argument("--attachments", required=True)
    parser.add_argument("--html2markdown", default="html2markdown")
    parser.add_argument(
        "--refill",
        action="store_true",
        help="also revisit archived messages whose stored body is empty",
    )
    parser.add_argument("--limit", type=int, default=100, help="new messages per run")
    parser.add_argument(
        "--max-pages",
        type=int,
        default=0,
        help="envelope pages to scan; 0 derives it from the archive size",
    )
    parser.add_argument("--page-size", type=int, default=100)
    parser.add_argument(
        "--start-page",
        type=int,
        default=1,
        help="first envelope page to read; resume a long backfill with the logged page",
    )
    parser.add_argument(
        "--known-limit",
        type=int,
        default=50000,
        help="cap on the archived-id set; must exceed the archive or the scan stalls",
    )
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    try:
        return Importer(args).run()
    except RuntimeError as exc:
        log(str(exc))
        return 2


if __name__ == "__main__":
    sys.exit(main())
