#!/usr/bin/env python3
"""Fixture for the email-archive importer's scan window.

The failure this pins is silent: an archive that outgrew a fixed window made
every run re-read the same known envelopes, import nothing, and exit 0 with a
warning. Measured on delphi 2026-11-26 — `--max-pages 20` over 3,516 archived
messages read the same 2,000 envelopes hourly while the INBOX held 7,555.

The mailbox is synthetic and ordered newest-first, exactly as an IMAP folder is,
so the assertions are about pages read and messages imported rather than about
himalaya.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import subprocess
import unittest
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "email_archive_import", ROOT / "modules" / "services" / "email-archive-import.py"
)
archive = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(archive)

PAGE = 100


def args(**overrides):
    base = dict(
        api="http://127.0.0.1:1",
        himalaya_config="/dev/null",
        account="",
        mailbox="inbox",
        label="",
        attachments="/tmp",
        html2markdown="cat",
        refill=False,
        limit=100,
        max_pages=0,
        page_size=PAGE,
        known_limit=50000,
        start_page=1,
        dry_run=False,
    )
    base.update(overrides)
    return SimpleNamespace(**base)


class FakeImporter(archive.Importer):
    """An importer whose mailbox is a list of Message-IDs, newest first."""

    def __init__(self, argv, mailbox_ids, archived_ids=(), text="", empty_ids=()):
        super().__init__(argv)
        self.mailbox_ids = list(mailbox_ids)
        self.archived = set(archived_ids)
        # A row an older run stored without text, and the text a re-read yields.
        self.empty = set(empty_ids)
        self.text = text
        self.pages_read = []
        self.posted = []

    def load_known(self):
        self.known = {
            message_id: (0 if message_id in self.empty else 100)
            for message_id in self.archived
        }
        self.label_count = len(self.archived)

    def envelopes(self, page):
        self.pages_read.append(page)
        start = (page - 1) * self.args.page_size
        window = self.mailbox_ids[start : start + self.args.page_size]
        return [
            {"id": str(index), "message-id": message_id}
            for index, message_id in enumerate(window, start=start)
        ]

    def message(self, _uid):
        if not self.text:
            return {"parts": [], "text_body": [], "html_body": [], "attachments": []}
        return {
            "parts": [{"body": {"Text": self.text}}],
            "text_body": [0],
            "html_body": [],
            "attachments": [],
        }

    def api_post(self, payload):
        self.posted.append(payload["messageId"])
        return {"ok": True}


def mailbox(new, old, fresh_prefix="new", old_prefix="old"):
    return [f"{fresh_prefix}{i}" for i in range(new)] + [
        f"{old_prefix}{i}" for i in range(old)
    ]


def run(importer):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = importer.run()
    return code, out.getvalue()


class WindowMathTest(unittest.TestCase):
    def test_derived_window_reaches_past_the_archive(self):
        importer = FakeImporter(args(limit=100, page_size=PAGE), [])
        # 3,516 archived: 3,616 messages plus two pages of slack at 100 a page.
        self.assertEqual(importer.pages_for(3516), 39)

    def test_zero_pages_stays_derived(self):
        importer = FakeImporter(args(max_pages=0, limit=100), [])
        self.assertEqual(importer.pages_for(0), 3)


class WideningTest(unittest.TestCase):
    def test_fixed_window_shorter_than_the_archive_is_widened(self):
        ids = mailbox(new=7555 - 3516, old=3516)
        importer = FakeImporter(
            args(max_pages=20, limit=5), ids, archived_ids=ids[:3516]
        )
        code, out = run(importer)
        self.assertEqual(code, 0)
        # limit 5 over 3,516 archived: ceil(3521/100) + 2 = 38 pages.
        self.assertIn("widening to 38 pages", out)
        self.assertEqual(importer.imported, 5)
        # The unseen run starts at envelope 3,517, which is on page 36.
        self.assertEqual(importer.pages_read[-1], 36)
        self.assertGreaterEqual(len(importer.pages_read), 20)

    def test_a_window_that_already_reaches_is_left_alone(self):
        ids = mailbox(new=50, old=0)
        importer = FakeImporter(args(max_pages=20, limit=100), ids)
        code, out = run(importer)
        self.assertEqual(code, 0)
        self.assertNotIn("widening", out)
        self.assertEqual(importer.imported, 50)

    def test_derived_window_is_not_widened(self):
        ids = mailbox(new=7555 - 3516, old=3516)
        importer = FakeImporter(args(max_pages=0, limit=5), ids, archived_ids=ids[:3516])
        _code, out = run(importer)
        self.assertNotIn("widening", out)
        self.assertEqual(importer.imported, 5)


class LimitTest(unittest.TestCase):
    def test_a_run_stops_at_the_limit_and_names_where_to_resume(self):
        ids = mailbox(new=3000, old=0)
        importer = FakeImporter(args(limit=100), ids)
        _code, out = run(importer)
        self.assertEqual(importer.imported, 100)
        self.assertEqual(importer.pages_read, [1])
        self.assertIn("resume with --start-page 1", out)

    def test_deep_backfill_resumes_from_the_logged_page(self):
        ids = mailbox(new=7555 - 3516, old=3516)
        importer = FakeImporter(
            args(max_pages=0, limit=5, start_page=30), ids, archived_ids=ids[:3516]
        )
        _code, out = run(importer)
        self.assertEqual(importer.pages_read[0], 30)
        self.assertEqual(importer.imported, 5)
        self.assertIn("from 30", out)

    def test_start_page_past_the_archive_imports_everything_it_reads(self):
        ids = mailbox(new=0, old=300)
        importer = FakeImporter(args(start_page=2, limit=100), ids)
        _code, _out = run(importer)
        self.assertEqual(importer.pages_read, [2])
        self.assertEqual(importer.imported, 100)


class RefillTest(unittest.TestCase):
    def test_a_refill_that_yields_text_is_counted(self):
        ids = mailbox(new=0, old=3)
        importer = FakeImporter(
            args(refill=True), ids, archived_ids=ids, empty_ids=ids, text="hello"
        )
        code, out = run(importer)
        self.assertEqual(code, 0)
        self.assertEqual(importer.imported, 0)
        self.assertEqual(importer.refilled, 3)
        self.assertIn("refilled 3", out)
        self.assertIn("still empty 0", out)

    def test_a_refill_that_leaves_the_text_empty_is_not_a_refill(self):
        # The re-read ran and the store still holds no text: the row is not
        # repaired, so a counter that says otherwise is a false green — the very
        # thing the exit rule at the end of the run exists to catch.
        ids = mailbox(new=0, old=3)
        importer = FakeImporter(args(refill=True), ids, archived_ids=ids, empty_ids=ids)
        code, out = run(importer)
        self.assertEqual(code, 0)
        self.assertEqual(importer.refilled, 0)
        self.assertEqual(importer.still_empty, 3)
        self.assertIn("refilled 0", out)
        self.assertIn("still empty 3", out)


class DryRunTest(unittest.TestCase):
    def test_dry_run_counts_without_posting(self):
        ids = mailbox(new=20, old=0)
        importer = FakeImporter(args(dry_run=True, limit=100), ids)
        code, _out = run(importer)
        self.assertEqual(code, 0)
        self.assertEqual(importer.imported, 20)
        self.assertEqual(importer.posted, [])


class TransientPageTest(unittest.TestCase):
    """A page fetch that exits silently is retried, not raised.

    Pins 2026-11-30: five envelope-list exits with empty stderr aborted their
    run, redded the unit and paged, while every other run that day imported
    mail normally and himalaya answered fine on the next call.
    """

    def setUp(self):
        self.real_run = archive.subprocess.run
        self.real_delay = archive.RETRY_DELAY_SECONDS
        archive.RETRY_DELAY_SECONDS = 0

    def tearDown(self):
        archive.subprocess.run = self.real_run
        archive.RETRY_DELAY_SECONDS = self.real_delay

    def _importer(self, responses):
        calls = []

        def fake_run(cmd, **_kwargs):
            calls.append(list(cmd))
            if responses:
                nxt = responses.pop(0)
                if isinstance(nxt, BaseException):
                    raise nxt
                return nxt
            return SimpleNamespace(
                returncode=0, stdout=json.dumps({"envelopes": []}), stderr=""
            )

        archive.subprocess.run = fake_run
        importer = archive.Importer(args(limit=100))

        def load_known():
            importer.known = {}
            importer.label_count = 0

        importer.load_known = load_known
        importer.message = lambda _uid: {
            "parts": [],
            "text_body": [],
            "html_body": [],
            "attachments": [],
        }
        importer.api_post = lambda _payload: {"ok": True}
        return importer, calls

    def test_a_silent_exit_is_retried_then_the_run_continues(self):
        importer, calls = self._importer(
            [
                SimpleNamespace(returncode=1, stdout="", stderr=""),
                SimpleNamespace(
                    returncode=0,
                    stdout=json.dumps(
                        {"envelopes": [{"id": "1", "message-id": "m1"}]}
                    ),
                    stderr="",
                ),
            ]
        )
        code, out = run(importer)
        self.assertEqual(code, 0)
        self.assertEqual(importer.imported, 1)
        self.assertIn("retry 1/2", out)
        # One failed page, one good page, then the empty page that ends the scan.
        self.assertEqual(len(calls), 3)

    def test_a_page_that_hangs_is_retried_then_the_run_continues(self):
        # A stuck call never answered, which is the same hiccup as the silent
        # exit: before the ladder caught TimeoutExpired, one hung page escaped
        # `envelopes` (no try around it) and redded the unit with a traceback.
        importer, calls = self._importer(
            [
                subprocess.TimeoutExpired(cmd="himalaya", timeout=300),
                SimpleNamespace(
                    returncode=0,
                    stdout=json.dumps(
                        {"envelopes": [{"id": "1", "message-id": "m1"}]}
                    ),
                    stderr="",
                ),
            ]
        )
        code, out = run(importer)
        self.assertEqual(code, 0)
        self.assertEqual(importer.imported, 1)
        self.assertIn("timed out after 300s, retry 1/2", out)
        # Hung page, good page, then the empty page that ends the scan.
        self.assertEqual(len(calls), 3)

    def test_the_ladder_outlasts_the_hiccup_not_the_call(self):
        # 2026-11-30: 86 s and 5.4 min between the silent exit and the next
        # failing call. Two waits must cover more than a minute of outage.
        self.assertGreaterEqual(self.real_delay * 2, 120)

    def test_a_silent_message_read_is_retried(self):
        importer, calls = self._importer(
            [
                SimpleNamespace(returncode=1, stdout="", stderr=""),
                SimpleNamespace(
                    returncode=0, stdout=json.dumps({"parts": []}), stderr=""
                ),
            ]
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            doc = archive.Importer.message(importer, "1")
        self.assertEqual(doc, {"parts": []})
        self.assertEqual(len(calls), 2)
        self.assertIn("himalaya message read exited 1, retry 1/2", out.getvalue())

    def test_a_page_that_never_answers_still_fails_the_run(self):
        importer, calls = self._importer(
            [
                SimpleNamespace(returncode=1, stdout="", stderr=""),
                SimpleNamespace(returncode=1, stdout="", stderr=""),
                SimpleNamespace(returncode=1, stdout="", stderr=""),
            ]
        )
        with self.assertRaises(RuntimeError):
            run(importer)
        self.assertEqual(len(calls), 3)
        self.assertEqual(importer.imported, 0)

    def test_the_failure_names_the_cause_himalaya_prints_on_stdout(self):
        # `--json` puts the error on stdout with an empty stderr, so a run that
        # logged stderr alone redded the unit with `exited 1:` and no cause.
        err = json.dumps({"error": "IMAP SELECT failed: NO Unknown Mailbox"})
        importer, _calls = self._importer(
            [SimpleNamespace(returncode=1, stdout=err, stderr="")] * 3
        )
        with self.assertRaises(RuntimeError) as caught:
            run(importer)
        self.assertIn("IMAP SELECT failed", str(caught.exception))


class OwnCopyTest(unittest.TestCase):
    """A relay-sent reply arrives in the inbox, and is labelled outbound.

    himalaya posts straight to the relay, so Gmail writes no copy in
    `[Gmail]/Sent Mail` and the sent importer never sees the reply. Measured
    2026-12-03: 11 of the operator's own replies sat unresolved in the triage
    queue because no sent row existed for them.
    """

    def test_an_inbox_copy_from_an_own_address_is_labelled_sent(self):
        importer = archive.Importer(args())
        importer.own_addresses = {"work@example.com"}
        self.assertEqual(importer.labels_for("Matt Ji <work@example.com>"), "inbox,sent")

    def test_a_recruiter_is_not_labelled_sent(self):
        importer = archive.Importer(args())
        importer.own_addresses = {"work@example.com"}
        self.assertEqual(importer.labels_for("Recruiter <recruiter@example.com>"), "inbox")

    def test_an_explicit_sent_label_is_not_duplicated(self):
        importer = archive.Importer(args(label="sent"))
        importer.own_addresses = {"work@example.com"}
        self.assertEqual(importer.labels_for("Matt Ji <work@example.com>"), "sent")

    def test_load_known_learns_the_addresses_the_sent_folder_holds(self):
        importer = archive.Importer(args())
        rows = [
            {"messageId": "s1", "sender": "Matt Ji <work@example.com>", "labels": ["sent"]},
            {"messageId": "i1", "sender": "Recruiter <recruiter@example.com>", "labels": ["inbox"]},
        ]
        importer.api_get = lambda path: rows
        importer.load_known()
        self.assertEqual(importer.own_addresses, {"work@example.com"})


if __name__ == "__main__":
    unittest.main()
