#!/usr/bin/env python3
"""Route unresolved archived mail with Postgres context, then one Jev decision.

Postgres is read first: unresolved verdicts come from jev-candidates, and every
candidate is checked against archived sent mail plus application links through
thread-context. Only a message Postgres cannot close reaches TypeSafe Jev. The
default is a dry run; --apply writes triage rows only. This never touches IMAP
and never sends mail.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from email.utils import parseaddr
from pathlib import Path

ROUTES = {
    "reply_needed": "a person or an agent should write a reply; do not close it",
    "appflow_update": "job-application pipeline state should be updated by agent:apps",
    "auto_resolve": "the thread is already answered or otherwise requires no action",
    "needs_human": "uncertain or sensitive enough that a human must read it",
}

WRITE_TIER = {
    "reply_needed": ("action", "human"),
    "appflow_update": ("action", "agent:apps"),
    "needs_human": ("review", "human"),
}


def normalize(row: dict) -> dict:
    aliases = {
        "messageId": "message_id",
        "threadId": "thread_id",
        "sentAt": "sent_at",
        "bodyPlain": "body_plain",
        "bodyLength": "body_length",
        "decidedAt": "decided_at",
    }
    return {aliases.get(k, k): v for k, v in row.items()}


def api_root(api: str) -> str:
    root = api.rstrip("/")
    return root[:-4] if root.endswith("/api") else root


def request_json(method: str, url: str, payload: dict | None = None, timeout: float = 30.0):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(
        url,
        data=data,
        headers={"content-type": "application/json"} if payload is not None else {},
        method=method,
    )
    with urllib.request.urlopen(req, timeout=timeout) as response:
        raw = response.read()
    return json.loads(raw) if raw else []


def archive_get(api: str, path: str, params: dict, timeout: float = 30.0):
    query = urllib.parse.urlencode({k: v for k, v in params.items() if v is not None})
    return request_json("GET", f"{api_root(api)}/api/{path}?{query}", timeout=timeout)


def archive_post(api: str, path: str, payload: dict, timeout: float = 30.0):
    return request_json("POST", f"{api_root(api)}/api/{path}", payload, timeout=timeout)


def parse_time(value):
    if not value:
        return None
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None


def sender_address(sender: str | None) -> str:
    return parseaddr(sender or "")[1] or (sender or "")


def candidates(api: str, lim: int, days: int, owner: str):
    rows = archive_get(api, "jev-candidates", {"lim": lim, "days": days, "owner": owner})
    return [normalize(row) for row in rows]


def thread_context(api: str, row: dict):
    rows = archive_get(
        api,
        "thread-context",
        {
            "sender": sender_address(row.get("sender")),
            "subject": row.get("subject") or "",
            "threadId": row.get("thread_id") or "",
        },
    )
    return [normalize(row) for row in rows]


def postgres_precheck(row: dict, context: list[dict]) -> dict | None:
    """Close only the obvious case: archived sent mail newer than the inbound.

    A subject-only match can be an old outbound thread, so a missing timestamp is
    not enough to auto-resolve. Application links are context for Jev, not proof
    that no reply is needed.
    """
    inbound_at = parse_time(row.get("sent_at"))
    for sent in context:
        sent_at = parse_time(sent.get("sent_at"))
        if inbound_at and sent_at and sent_at > inbound_at:
            return {
                "route": "auto_resolve",
                "probability": 1.0,
                "margin": 1.0,
                "status": "selected",
                "provider": "postgres",
                "jev_called": False,
                "reason": f"sent reply archived after the inbound message ({sent.get('message_id')})",
            }
    return None


def compact_context(context: list[dict]) -> dict:
    applications = []
    seen = set()
    for sent in context:
        for app in sent.get("applications") or []:
            key = app.get("id")
            if key and key not in seen:
                seen.add(key)
                applications.append(app)
    return {
        "sent_count": len(context),
        "sent": [
            {
                "message_id": row.get("message_id"),
                "subject": row.get("subject"),
                "sent_at": row.get("sent_at"),
                "recipients": row.get("recipients"),
            }
            for row in context[:3]
        ],
        "applications": applications[:8],
    }


def build_state(row: dict, context: list[dict]) -> dict:
    body = (row.get("body_plain") or "")[:2200]
    return {
        "message": {
            "sender": row.get("sender"),
            "subject": row.get("subject"),
            "sent_at": row.get("sent_at"),
            "current_tier": row.get("tier"),
            "current_owner": row.get("owner"),
            "current_reason": row.get("reason"),
            "body_excerpt": body,
        },
        "postgres_context": compact_context(context),
        "instructions": "Choose exactly one route. Use the archived sent-mail context before deciding a reply is needed.",
    }


def jev_payload(row: dict, context: list[dict]) -> dict:
    return {
        "state": build_state(row, context),
        "questions": {
            "route": {
                "type": "choice",
                "instructions": "What should happen to this unresolved email?",
                "criteria": ROUTES,
            }
        },
    }


def load_env_key(path: Path, key: str) -> str:
    if os.environ.get(key):
        return os.environ[key]
    try:
        for line in path.read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            name, value = line.split("=", 1)
            name = name.strip()
            if name.startswith("export "):
                name = name[7:].strip()
            if name == key:
                return value.strip().strip('"').strip("'")
    except OSError:
        pass
    return ""


def probabilities_margin(probabilities: dict) -> float:
    ranked = sorted((float(v) for v in probabilities.values()), reverse=True)
    if not ranked:
        return 0.0
    return ranked[0] - (ranked[1] if len(ranked) > 1 else 0.0)


def parse_wire_decision(response: dict, min_probability: float, min_margin: float) -> dict:
    answer = ((response or {}).get("answers") or {}).get("route") or {}
    choice = answer.get("choice")
    probabilities = answer.get("probabilities") or {}
    if choice not in ROUTES or choice not in probabilities:
        raise RuntimeError("Jev response did not contain a valid route choice")
    probability = float(probabilities[choice])
    margin = probabilities_margin(probabilities)
    return {
        "route": choice,
        "probability": probability,
        "margin": margin,
        "status": "selected" if probability >= min_probability and margin >= min_margin else "needs_review",
        "provider": "typesafe",
        "jev_called": True,
    }


def decide_with_cli(payload: dict, min_probability: float, min_margin: float) -> dict | None:
    binary = shutil.which(os.environ.get("JEV_DECIDE_BIN", "jev-decide"))
    if not binary and not os.environ.get("JEV_ROUTE_NO_RESOLVE"):
        resolver = Path(__file__).with_name("nix-tool.sh")
        try:
            proc = subprocess.run(
                ["bash", str(resolver), "resolve", "jev"],
                capture_output=True,
                text=True,
                timeout=120,
            )
            if proc.returncode == 0:
                binary = proc.stdout.strip().splitlines()[-1]
        except (OSError, subprocess.TimeoutExpired, IndexError):
            binary = None
    if not binary:
        return None
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
        json.dump(payload, handle)
        path = handle.name
    try:
        proc = subprocess.run(
            [
                binary,
                "decide",
                "--provider",
                os.environ.get("JEV_PROVIDER", "typesafe"),
                "--min-probability",
                str(min_probability),
                "--min-margin",
                str(min_margin),
                path,
            ],
            capture_output=True,
            text=True,
            timeout=45,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass
    if proc.returncode not in (0, 2):
        return None
    try:
        doc = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None
    decision = ((doc.get("decisions") or {}).get("route") or {})
    if decision.get("value") in ROUTES:
        return {
            "route": decision["value"],
            "probability": float(decision.get("probability") or 0),
            "margin": float(decision.get("margin") or 0),
            "status": decision.get("status") or "needs_review",
            "provider": os.environ.get("JEV_PROVIDER", "typesafe"),
            "jev_called": True,
        }
    response = doc.get("response")
    if response:
        try:
            return parse_wire_decision(response, min_probability, min_margin)
        except RuntimeError:
            return None
    return None


def decide_with_typesafe(payload: dict, min_probability: float, min_margin: float, timeout: float) -> dict:
    cli = decide_with_cli(payload, min_probability, min_margin)
    if cli:
        return cli
    key = load_env_key(Path.home() / ".hermes" / ".env", "TYPESAFE_API_KEY")
    if not key:
        raise RuntimeError("jev-decide unavailable and TYPESAFE_API_KEY is not set")
    body = dict(payload)
    body["model"] = os.environ.get("JEV_MODEL", "jev-latest")
    req = urllib.request.Request(
        os.environ.get("JEV_URL", "https://api.typesafe.ai/v1/systemone"),
        data=json.dumps(body).encode(),
        headers={"content-type": "application/json", "authorization": f"Bearer {key}"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout) as response:
        wire = json.load(response)
    return parse_wire_decision(wire, min_probability, min_margin)


def decision_for(row: dict, context: list[dict], args) -> dict:
    precheck = postgres_precheck(row, context)
    if precheck:
        return precheck
    payload = jev_payload(row, context)
    try:
        decision = decide_with_typesafe(payload, args.min_probability, args.min_margin, args.jev_timeout)
    except (RuntimeError, urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        return {
            "route": "needs_human",
            "probability": None,
            "margin": None,
            "status": "model_unavailable",
            "provider": None,
            "jev_called": False,
            "reason": str(exc),
        }
    decision["reason"] = f"jev {decision['route']} p={decision['probability']:.2f} margin={decision['margin']:.2f}"
    return decision


def write_plan(row: dict, decision: dict) -> dict | None:
    route = decision.get("route")
    message_id = row.get("message_id")
    if route == "auto_resolve":
        return {"endpoint": "triage-resolve", "payload": {"messageId": message_id}}
    if route in WRITE_TIER:
        tier, owner = WRITE_TIER[route]
        return {
            "endpoint": "triage-upsert",
            "payload": {
                "messageId": message_id,
                "classifier": "jev-mail-router-v1",
                "tier": tier,
                "owner": owner,
                "reason": decision.get("reason") or route,
                "confidence": decision.get("probability") or 0.0,
            },
        }
    return None


def route_one(api: str, row: dict, args) -> dict:
    context = thread_context(api, row)
    decision = decision_for(row, context, args)
    plan = write_plan(row, decision)
    writable = bool(plan and decision.get("status") == "selected")
    result = {
        "message_id": row.get("message_id"),
        "subject": row.get("subject"),
        "sender": row.get("sender"),
        "route": decision.get("route"),
        "status": decision.get("status"),
        "provider": decision.get("provider"),
        "probability": decision.get("probability"),
        "margin": decision.get("margin"),
        "jev_called": decision.get("jev_called"),
        "sent_context": len(context),
        "application_context": sum(len(row.get("applications") or []) for row in context),
        "reason": decision.get("reason"),
        "planned_write": plan,
        "written": False,
    }
    if args.apply and writable:
        archive_post(api, plan["endpoint"], plan["payload"])
        result["written"] = True
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--api", default=os.environ.get("EMAIL_ARCHIVE_API", "http://127.0.0.1:8080"))
    parser.add_argument("--lim", type=int, default=25)
    parser.add_argument("--days", type=int, default=14)
    parser.add_argument("--owner", default="")
    parser.add_argument("--min-probability", type=float, default=0.8)
    parser.add_argument("--min-margin", type=float, default=0.15)
    parser.add_argument("--jev-timeout", type=float, default=30.0)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    if args.dry_run:
        args.apply = False
    try:
        rows = candidates(args.api, args.lim, args.days, args.owner)
        results = [route_one(args.api, row, args) for row in rows]
    except (urllib.error.URLError, RuntimeError, json.JSONDecodeError) as exc:
        print(json.dumps({"error": str(exc)}, indent=2), file=sys.stderr)
        return 1
    counts = {}
    for row in results:
        counts[row["route"]] = counts.get(row["route"], 0) + 1
    print(
        json.dumps(
            {
                "dry_run": not args.apply,
                "scanned": len(results),
                "written": sum(1 for row in results if row["written"]),
                "routes": counts,
                "messages": results,
            },
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
