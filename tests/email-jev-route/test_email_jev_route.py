#!/usr/bin/env python3
import importlib.util
import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("email_jev_route", ROOT / "scripts/task/email-jev-route.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

FIXTURES = Path(__file__).parent / "fixtures"


def fixture(name):
    return json.loads((FIXTURES / name).read_text())


class EmailJevRouteTest(unittest.TestCase):
    def test_newer_sent_mail_closes_before_jev(self):
        row = mod.normalize(fixture("candidate.json"))
        context = [mod.normalize(x) for x in fixture("thread-context.json")]
        decision = mod.postgres_precheck(row, context)
        self.assertIsNotNone(decision)
        self.assertEqual(decision["route"], "auto_resolve")
        self.assertFalse(decision["jev_called"])
        self.assertEqual(decision["provider"], "postgres")

    def test_older_sent_mail_is_not_a_reply(self):
        row = mod.normalize(fixture("candidate.json"))
        context = [mod.normalize(x) for x in fixture("thread-context.json")]
        context[0]["sent_at"] = "2026-11-20T09:00:00Z"
        self.assertIsNone(mod.postgres_precheck(row, context))

    def test_payload_carries_postgres_context_and_closed_route_vocabulary(self):
        row = mod.normalize(fixture("candidate.json"))
        context = [mod.normalize(x) for x in fixture("thread-context.json")]
        payload = mod.jev_payload(row, context)
        criteria = payload["questions"]["route"]["criteria"]
        self.assertEqual(set(criteria), {"reply_needed", "appflow_update", "auto_resolve", "needs_human"})
        self.assertEqual(payload["state"]["postgres_context"]["applications"][0]["id"], "acme-platform")
        self.assertEqual(payload["state"]["postgres_context"]["sent_count"], 1)

    def test_wire_decision_thresholds(self):
        wire = {"answers": {"route": {"choice": "reply_needed", "probabilities": {"reply_needed": 0.82, "needs_human": 0.18}}}}
        selected = mod.parse_wire_decision(wire, 0.8, 0.15)
        self.assertEqual(selected["status"], "selected")
        self.assertAlmostEqual(selected["margin"], 0.64)
        wire["answers"]["route"]["probabilities"] = {"reply_needed": 0.82, "needs_human": 0.18, "auto_resolve": 0.0}
        wire["answers"]["route"]["probabilities"]["needs_human"] = 0.70
        review = mod.parse_wire_decision(wire, 0.8, 0.15)
        self.assertEqual(review["status"], "needs_review")

    def test_write_plans_are_archive_only_and_camel_case(self):
        row = mod.normalize(fixture("candidate.json"))
        auto = mod.write_plan(row, {"route": "auto_resolve", "reason": "answered", "probability": 1.0})
        self.assertEqual(auto, {"endpoint": "triage-resolve", "payload": {"messageId": "inbound-1"}})
        app = mod.write_plan(row, {"route": "appflow_update", "reason": "job pipeline", "probability": 0.9})
        self.assertEqual(app["endpoint"], "triage-upsert")
        self.assertEqual(set(app["payload"]), {"messageId", "classifier", "tier", "owner", "reason", "confidence"})
        self.assertEqual(app["payload"]["owner"], "agent:apps")


    def test_route_one_does_not_call_model_when_postgres_closes(self):
        row = mod.normalize(fixture("candidate.json"))
        context = [mod.normalize(x) for x in fixture("thread-context.json")]
        class Args:
            min_probability = 0.8
            min_margin = 0.15
            jev_timeout = 1
            apply = False
        calls = []
        old_context, old_decide = mod.thread_context, mod.decide_with_typesafe
        try:
            mod.thread_context = lambda api, r: context
            mod.decide_with_typesafe = lambda *a: calls.append(a) or (_ for _ in ()).throw(AssertionError("model called"))
            out = mod.route_one("http://example", row, Args())
        finally:
            mod.thread_context, mod.decide_with_typesafe = old_context, old_decide
        self.assertEqual(calls, [])
        self.assertEqual(out["route"], "auto_resolve")
        self.assertFalse(out["jev_called"])
        self.assertEqual(out["planned_write"]["endpoint"], "triage-resolve")

    def test_sender_address_and_api_root(self):
        self.assertEqual(mod.sender_address("Recruiter <recruiter@example.com>"), "recruiter@example.com")
        self.assertEqual(mod.api_root("http://127.0.0.1:8080/api"), "http://127.0.0.1:8080")


if __name__ == "__main__":
    unittest.main()
