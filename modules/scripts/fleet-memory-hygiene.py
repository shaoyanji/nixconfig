#!/usr/bin/env python3
"""fleet-memory-hygiene — read-only supersession, contradiction and decay report.

Marks, never deletes. Dry-run only: APPLY=1 is refused. Classes events,
decisions, procedures, preferences and ephemeral rows with a TTL policy, and
lists distillation candidates (compressed entries with pointers to originals,
authority `distilled` — originals always win on conflict).
"""
import collections, json, os, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
ROOT = os.environ.get("FLEET_MEMORY_ROOT", os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
XS_URL = os.environ.get("XS_TURNS_URL", "https://delphi.cloudforest-kardashev.ts.net:8449")

TTL_DAYS = {"event": 14, "ephemeral": 2, "decision": 180,
            "procedure": 365, "preference": 0, "open": 90}


def load_xs():
    tok = os.environ.get("AGENT_TURNS_TOKEN", "")
    if not tok:
        env = subprocess.run(
            ["bash", "-lc", f"cd {ROOT} && source scripts/task/lib/paths.sh >/dev/null 2>&1 && "
             "secret_get '[\"agent-turns-token\"]'"], capture_output=True, text=True)
        tok = env.stdout.strip() if env.returncode == 0 else ""
    if len(tok) < 32:
        return []
    # Windowed xs read (repo/source windows over shim's 2000-frame scan), same
    # cache as fleet-memory.py so hygiene sees >200 events without a second API.
    import fleet_memory_shim as fm
    return fm.windowed_events(XS_URL, tok)


def base_outcome(e):
    return (e.get("outcome") or "").split(":")[0].strip()


def note_class(n):
    kind, status = n.get("kind", ""), n.get("status", "")
    if kind == "decision" and status in ("DELIVERED", "ACCEPTED"):
        return "decision"
    if kind in ("reference", "handoff"):
        return "procedure"
    if kind == "open" and ("prefer" in (n.get("title", "") + n.get("summary", "")).lower()):
        return "preference"
    if status in ("OPEN", "PROPOSED", "IN FLIGHT", "BLOCKED"):
        return "open"
    return "ephemeral" if kind == "experiment" and status == "REJECTED" else "decision"


def main():
    if os.environ.get("APPLY") == "1":
        print("fleet-memory-hygiene: APPLY=1 refused; this pass is dry-run only", file=sys.stderr)
        return 2
    xs = load_xs()
    notes = json.load(open(ROOT + "/lib/agent-notes/notes.json")).get("notes", [])
    now = time.time()

    by_subj = collections.defaultdict(list)
    for e in xs:
        by_subj[e.get("subject", "")].append(e)
    for rows in by_subj.values():
        rows.sort(key=lambda e: (e.get("ts") or "", e.get("id") or ""))

    supersession, contradictions, distill = [], [], []
    for subj, rows in by_subj.items():
        newest = rows[-1]
        for old in rows[:-1]:
            supersession.append({
                "subject": subj, "older": "xs:" + old["id"], "older_ts": old.get("ts"),
                "superseded_by": "xs:" + newest["id"], "newest_ts": newest.get("ts"),
                "older_outcome": base_outcome(old), "newest_outcome": base_outcome(newest),
            })
        for a, b in zip(rows, rows[1:]):
            pair = (base_outcome(a), base_outcome(b))
            if pair in {("done", "blocked"), ("done", "failed"),
                        ("blocked", "done"), ("failed", "done")}:
                contradictions.append({
                    "type": "xs_outcome_flip", "subject": subj,
                    "before": "xs:" + a["id"], "before_ts": a.get("ts"), "before_state": pair[0],
                    "after": "xs:" + b["id"], "after_ts": b.get("ts"), "after_state": pair[1],
                    "action": (b.get("action") or "")[:160],
                })
        if len(rows) >= 3:
            chars = sum(len(str(e.get("action") or "")) + len(str(e.get("rationale") or "")) for e in rows)
            distill.append({
                "subject": subj, "turns": len(rows),
                "pointers": ["xs:" + e["id"] for e in rows],
                "newest": "xs:" + newest["id"],
                "estimated_input_chars": chars,
                "distilled_chars_est": 360,
                "authority": "distilled",
            })

    notes_by_id = {n["note"]: n for n in notes}
    for n in notes:
        for s in (n.get("supersedes") or []):
            prev = notes_by_id.get(str(s))
            if prev:
                supersession.append({
                    "subject": "note:" + n["note"], "older": "note:" + prev["note"],
                    "older_ts": prev.get("date"), "superseded_by": "note:" + n["note"],
                    "newest_ts": n.get("date"),
                    "older_outcome": prev.get("status"), "newest_outcome": n.get("status"),
                })
    titles = collections.defaultdict(list)
    for n in notes:
        titles[(n.get("title") or "").lower().strip()].append(n)
    for title, group in titles.items():
        statuses = {n.get("status") for n in group}
        if len(group) > 1 and ("REJECTED" in statuses or "CLOSED" in statuses) and \
                ("DELIVERED" in statuses or "ACCEPTED" in statuses):
            contradictions.append({
                "type": "note_status_conflict", "title": title[:120],
                "notes": [{"id": "note:" + n["note"], "status": n.get("status"), "date": n.get("date")}
                          for n in group],
            })

    decay = collections.defaultdict(lambda: collections.Counter())
    rows_in = [("event", (e.get("ts") or "")[:10], "xs:" + e["id"]) for e in xs]
    rows_in += [(note_class(n), n.get("date", ""), "note:" + n["note"]) for n in notes]
    would_prune = []
    for cls, date, ref in rows_in:
        ttl = TTL_DAYS[cls]
        try:
            age = (now - time.mktime(time.strptime(date[:10], "%Y-%m-%d"))) / 86400
        except (ValueError, TypeError):
            age = 0.0
        state = "live" if ttl == 0 or age <= ttl else "warm" if age <= ttl * 2 else "stale"
        if state == "stale":
            state = "expired"
        decay[cls][state] += 1
        if state == "expired":
            would_prune.append({"ref": ref, "class": cls, "age_days": round(age, 1), "ttl_days": ttl})

    report = {
        "dry_run": True, "generated": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "ttl_days": TTL_DAYS,
        "totals": {"xs": len(xs), "notes": len(notes),
                   "supersession_edges": len(supersession), "contradictions": len(contradictions),
                   "distill_clusters": len(distill), "would_prune": len(would_prune)},
        "supersession": supersession[:60], "contradictions": contradictions[:60],
        "distillation": distill[:40], "decay": {k: dict(v) for k, v in decay.items()},
        "would_prune_sample": would_prune[:40],
    }
    out = os.environ.get("OUT")
    if out:
        open(out, "w").write(json.dumps(report, ensure_ascii=False, indent=1))
    mode = os.environ.get("MODE", "")
    if mode == "contradictions":
        print(json.dumps({"dry_run": True, "contradictions": report["contradictions"]}, ensure_ascii=False))
        return 0
    print(json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
