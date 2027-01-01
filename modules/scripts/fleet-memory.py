#!/usr/bin/env python3
"""fleet-memory — one bounded, provenance-first retrieval interface.

Fuses local BM25 (xs turns, design notes, git history, repo docs), 1-hop note
lineage, xs recency/liveness, and optional qdrant vector recall through weighted
reciprocal rank fusion. Every result carries source, timestamp and authority.

Read-only: never writes to xs, notes, qdrant or the repo. Credentials are read
in-process only and never printed. Env: Q, K, FORMAT, NO_QDRANT, WEIGHTS,
HOST, SCOPE.
"""
import collections, hashlib, json, math, os, re, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
ROOT = os.environ.get("FLEET_MEMORY_ROOT", os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
XS_URL = os.environ.get("XS_TURNS_URL", "https://delphi.cloudforest-kardashev.ts.net:8449")
XS_CACHE = os.path.expanduser("~/.local/state/fleet-memory/xs-window.json")
XS_TTL = int(os.environ.get("XS_TTL", "300"))
STOP = {"the", "and", "for", "with", "from", "that", "this", "into", "not", "was", "are", "has", "have"}
SECRET_RE = re.compile(
    r"(sk-[A-Za-z0-9_-]{16,}|Bearer\s+[A-Za-z0-9._-]{16,}|"
    r"postgres(?:ql)?://[^\s\"']+|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|"
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----|([Pp]assword|[Tt]oken|[Ss]ecret)=[^\s\"',;&]{8,})")


def redact(s):
    return SECRET_RE.sub("[REDACTED]", str(s or ""))


def toks(s):
    return [w for w in re.findall(r"[a-z0-9][a-z0-9_.-]{2,}", (s or "").lower()) if w not in STOP]


def xs_token():
    tok = os.environ.get("AGENT_TURNS_TOKEN", "")
    if tok:
        return tok
    import urllib.request
    env = subprocess.run(
        ["bash", "-lc", f"cd {ROOT} && source scripts/task/lib/paths.sh >/dev/null 2>&1 && "
         "secret_get '[\"agent-turns-token\"]'"],
        capture_output=True, text=True)
    return env.stdout.strip() if env.returncode == 0 else ""


def load_xs():
    """Windowed xs read (>200 events via repo/source windows), cached 300 s."""
    import fleet_memory_shim as fm
    events = fm.windowed_events(XS_URL, xs_token(), force=os.environ.get("XS_WINDOW") == "1")
    newest = {}
    for e in events:
        s = e.get("subject", "")
        if s not in newest or (e.get("ts", "") or "") > (newest[s].get("ts", "") or ""):
            newest[s] = e
    docs = []
    for e in events:
        ref = "xs:" + e["id"]
        live = newest.get(e.get("subject", ""), {}).get("id") == e["id"]
        docs.append({
            "id": ref, "store": "xs", "authority": "bus", "ts": e.get("ts", ""),
            "host": "delphi", "live": live,
            "superseded_by": None if live else "xs:" + newest[e["subject"]]["id"],
            "subject": e.get("subject", ""),
            "title": e.get("subject", ""),
            "text": " ".join(str(e.get(k) or "") for k in ("subject", "action", "rationale", "claims", "outcome")),
        })
    return docs


def load_notes():
    p = ROOT + "/lib/agent-notes/notes.json"
    if not os.path.exists(p):
        return []
    data = json.load(open(p))
    out = []
    for n in data.get("notes", []):
        out.append({
            "id": "note:" + n["note"], "store": "notes", "authority": "design",
            "ts": n.get("date", ""), "host": "fleet", "live": True,
            "subject": n["note"], "title": n.get("title", ""),
            "text": " ".join([n["note"], str(n.get("title") or ""), str(n.get("summary") or ""),
                              " ".join(str(x) for x in n.get("refs", []))]),
            "lineage": [str(x) for x in (n.get("from", []) or [])]
                       + [str(x) for x in (n.get("supersedes", []) or [])],
            "supersedes": [str(x) for x in (n.get("supersedes", []) or [])],
            "status": n.get("status", ""),
        })
    return out


def load_git(limit=7000):
    p = subprocess.run(
        ["git", "-C", ROOT, "log", "--all", "-n", str(limit), "--pretty=format:%H%x1f%s%x1f%cs"],
        capture_output=True, text=True)
    lines = [l for l in p.stdout.splitlines() if "\x1f" in l]
    out = []
    for ix, line in enumerate(lines):
        parts = line.split("\x1f")
        if len(parts) != 3:
            continue
        sha, subj, date = parts
        out.append({
            "id": "git:" + sha[:12], "store": "git", "authority": "repo",
            "ts": date, "host": "fleet", "live": True,
            "recency": 1.0 - ix / max(len(lines), 1),
            "subject": subj, "title": subj, "text": sha[:12] + " " + subj,
        })
    return out


def load_docs(limit=1200):
    out = []
    for base in ("docs", ".agents/skills"):
        d = os.path.join(ROOT, base)
        for dirpath, _, names in os.walk(d):
            for fn in names:
                if not fn.endswith(".md"):
                    continue
                path = os.path.join(dirpath, fn)
                if os.path.getsize(path) > 60000:
                    continue
                try:
                    text = open(path).read()
                except OSError:
                    continue
                rel = os.path.relpath(path, ROOT)
                for ix, para in enumerate(re.split(r"\n\s*\n", text)):
                    if len(para) < 40:
                        continue
                    out.append({
                        "id": f"doc:{rel}#{ix}", "store": "docs", "authority": "repo",
                        "ts": "", "host": "fleet", "live": True,
                        "subject": rel, "title": rel, "text": para[:2000],
                    })
                    if len(out) >= limit:
                        return out
    return out


def bm25(docs, query, k1=1.2, b=0.75):
    if not docs:
        return {}
    q = toks(query)
    if not q:
        return {}
    freq = [dict((t, len(re.findall(r"(?:^|[^a-z0-9])" + re.escape(t) + r"(?:[^a-z0-9]|$)",
                                    d["text"].lower()))) for t in q if t in d["text"].lower()) for d in docs]
    n = len(docs)
    df = {}
    for f in freq:
        for t in f:
            df[t] = df.get(t, 0) + 1
    idf = {t: math.log(1 + (n - c + 0.5) / (c + 0.5)) for t, c in df.items()}
    avgdl = sum(len(d["text"].split()) for d in docs) / n or 1.0
    scores = {}
    for i, d in enumerate(docs):
        dl = len(d["text"].split()) or 1
        s = 0.0
        for t, tf in freq[i].items():
            s += idf[t] * (tf * (k1 + 1)) / (tf + k1 * (1 - b + b * dl / avgdl))
        # Exact-id / subject key match is the exact-name signal embeddings fumble.
        ident = (d["subject"] + " " + d["id"]).lower()
        for t in q:
            if re.search(r"(?:^|[^a-z0-9])" + re.escape(t) + r"(?:[^a-z0-9]|$)", ident):
                s += 8.0
        if d["store"] == "git":
            s *= 1.0 + float(os.environ.get("GIT_RECENCY", "0.5")) * d.get("recency", 0.0)
        if d["store"] == "xs":
            if not d["live"]:
                s *= 0.5  # superseded turns are demoted, never deleted
            elif d.get("title", "").lower() == query.strip().lower():
                s *= 1.3
        scores[d["id"]] = s
    return scores


def lineage_boost(docs, scores):
    by_id = {d["id"]: d for d in docs}
    boost = {}
    for did, s in scores.items():
        d = by_id.get(did, {})
        for rel in d.get("lineage", [])[:8]:
            rid = "note:" + rel
            if rid in by_id:
                boost[rid] = max(boost.get(rid, 0.0), s * 0.35)
    for rid, s in boost.items():
        scores[rid] = scores.get(rid, 0.0) + s
    return scores


def qdrant_hits(query, k):
    p = subprocess.run(
        ["python3", ROOT + "/modules/scripts/qdrant-fleet.py", "ask", "--limit", str(k), query],
        capture_output=True, text=True, cwd=ROOT)
    if p.returncode != 0:
        return []
    try:
        return json.loads(p.stdout)
    except Exception:
        return []


def main():
    t0 = time.perf_counter()
    q = os.environ.get("Q", "").strip()
    k = int(os.environ.get("K", "8"))
    fmt = os.environ.get("FORMAT", "json")
    no_qdrant = os.environ.get("NO_QDRANT", "") == "1"
    scope = os.environ.get("SCOPE", "fleet")
    host = os.environ.get("HOST", "*")
    stats = os.environ.get("STATS") == "1"
    log = os.environ.get("LOG") == "1"
    weights = json.loads(os.environ.get("WEIGHTS", '{"xs":1.0,"notes":1.0,"git":1.5,"docs":0.4,"qdrant":0.0}'))
    if not q and not stats:
        print("fleet-memory: Q= required", file=sys.stderr)
        return 2
    if scope == "peer-private":
        # Per-peer A2A DMs stay behind the peer token; never enter shared retrieval.
        print(json.dumps({"query": q, "scope": scope, "results": [],
                          "note": "peer-private: use A2A peer DM with per-peer token"}))
        return 0

    docs = load_xs() + load_notes() + load_git() + load_docs()
    if host != "*":
        docs = [d for d in docs if d.get("host") in ("fleet", host)]
    if stats:
        print(json.dumps({"scope": scope, "host": host, "docs": len(docs),
                          "by_store": {s: sum(1 for d in docs if d["store"] == s)
                                       for s in ("xs", "notes", "git", "docs")},
                          "rebuild_ms": round((time.perf_counter() - t0) * 1000, 1)}))
        return 0
    by_store = {}
    for d in docs:
        by_store.setdefault(d["store"], []).append(d)
    scores = bm25(docs, q)
    scores = lineage_boost(docs, scores)
    ranked = {}
    for store, sdocs in by_store.items():
        ids = sorted((d["id"] for d in sdocs), key=lambda i: -scores.get(i, 0.0))
        cap = min(int(os.environ.get("GIT_CAP", "10")), k) if store == "git" else (
            min(3, k) if store == "docs" else k)
        ranked[store] = [i for i in ids if scores.get(i, 0.0) > 0][:cap]
    if not no_qdrant:
        ranked["qdrant"] = [h.get("ref", "") for h in qdrant_hits(q, k)]

    by_id = {d["id"]: d for d in docs}
    fused = {}
    for store, ids in ranked.items():
        w = weights.get(store, 1.0)
        for rank, ref in enumerate(ids):
            fused[ref] = fused.get(ref, 0.0) + w / (60 + rank + 1)
    # Exact design-note key beats generic commit traffic (authority design > repo).
    for ref, d in by_id.items():
        if d.get("authority") == "design":
            ident = (d.get("subject", "") + " " + d.get("title", "") + " " + ref).lower()
            if re.search(r"(?:^|[^a-z0-9])" + re.escape(q.lower()) + r"(?:[^a-z0-9]|$)", ident):
                fused[ref] = fused.get(ref, 0.0) + 0.01
    order = sorted(fused, key=lambda r: -fused[r])[:k]
    results = []
    for ref in order:
        d = by_id.get(ref)
        if d:
            results.append({
                "id": ref, "source": d["store"], "authority": d["authority"],
                "ts": d["ts"], "host": d["host"], "live": d["live"],
                "superseded_by": d.get("superseded_by"),
                "title": redact(d["title"])[:140], "snippet": redact(d["text"])[:240],
                "score": round(fused[ref], 5),
            })
        else:
            results.append({
                "id": ref, "source": "qdrant", "authority": "index",
                "ts": "", "host": "fleet", "live": True, "score": round(fused[ref], 5),
            })
    out = {"query": redact(q), "k": k, "degraded": no_qdrant, "ms": round((time.perf_counter() - t0) * 1000, 1),
           "results": results}
    brief = fmt == "brief"
    top = results[:min(5, k)]
    auth = [r for r in top if r["authority"] != "index"]
    gap = (top[0]["score"] / top[1]["score"]) if len(top) > 1 and top[1]["score"] > 0 else 9.0
    exact = bool(re.search(r"(?:^|[^a-z0-9])" + re.escape(q.lower()) + r"(?:[^a-z0-9]|$)",
                           (auth[0].get("title", "") + " " + auth[0]["id"]).lower())) if auth else False
    confidence = ("high" if auth and (gap >= 1.8 or exact) else
                  "low" if auth else "none")
    if log:
        log_dir = os.path.expanduser("~/.local/state/fleet-memory")
        os.makedirs(log_dir, exist_ok=True)
        rec = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
               "q_sha": hashlib.sha256(q.encode()).hexdigest()[:16],
               "scope": scope, "host": host, "k": k, "degraded": no_qdrant,
               "confidence": confidence, "ms": round((time.perf_counter() - t0) * 1000, 1),
               "sources_hit": sorted(set(r["source"] for r in results)),
               "result_ids": [r["id"] for r in results[:k]]}
        with open(log_dir + "/query-log.jsonl", "a") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    if brief:
        if confidence == "none":
            top = []  # never feed index-only noise to the weak model
        lines = [f"CONFIDENCE={confidence} QUERY={redact(q)[:60]}"]
        for r in top:
            add = (" => " + r.get("snippet", "")[:120].replace("\n", " ")) if r.get("snippet") and top.index(r) < 3 else ""
            lines.append(f"{r['source']}|{r['authority']}|{r['ts'][:10]}|{r['live']}|{r['id']}|"
                         + (r.get("superseded_by") or "-") + "|" + r.get("title", "")[:56] + add)
        print("\n".join(lines))
        return 0
    if fmt == "toon":
        for r in results:
            print(f"{r['source']}|{r['authority']}|{r['ts']}|{r['id']}|{r.get('title','')[:80]}")
        return 0
    print(json.dumps(out, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
