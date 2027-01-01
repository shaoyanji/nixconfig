#!/usr/bin/env python3
"""Weekly self-report over fleet-memory query logs (dry-run, bounded).

Reads ~/.local/state/fleet-memory/query-log.jsonl (hashed queries, no raw text)
and prints hit rate, stale-answer incidents, degraded count, mean latency and
cost per answer. No writes; no secrets.
"""
import collections, json, os, sys

LOG = os.path.expanduser("~/.local/state/fleet-memory/query-log.jsonl")


def main():
    rows = [json.loads(l) for l in open(LOG) if l.strip()] if os.path.exists(LOG) else []
    n = len(rows)
    conf = collections.Counter(r.get("confidence", "unknown") for r in rows)
    degraded = sum(1 for r in rows if r.get("degraded"))
    stale = sum(1 for r in rows if any(str(x).startswith("xs:") for x in r.get("result_ids", []))
                and r.get("confidence") != "high")
    report = {
        "queries": n,
        "hit_rate_high": round(conf["high"] / n, 4) if n else 0.0,
        "confidence": dict(conf),
        "stale_answer_incidents": stale,
        "degraded_queries": degraded,
        "mean_ms": round(sum(r.get("ms", 0) for r in rows) / n, 1) if n else 0.0,
        "cost_per_answer_usd": 0.0,
        "note": "cost=0 for the hold-the-line Nous OAuth free route; freebuff pane cost is not in this log",
    }
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
