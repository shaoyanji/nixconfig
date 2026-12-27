#!/usr/bin/env python3
"""qdrant-fleet — semantic memory over the fleet's own corpus, on Qdrant Cloud free tier.

One collection (`fleet`, 384d cosine), cloud-inference embeddings
(sentence-transformers/all-minilm-l6-v2 — text goes in where a vector would go,
so no local embedding stack exists). Sources: vault notes, nixconfig docs,
the email archive. Incremental by content hash; state in
~/.local/state/qdrant-fleet/state.json.

Dependency-free on purpose: urllib REST, so any python3 runs it and no host
carries pip cruft. Credentials: $QDRANT_API_KEY/$QDRANT_URL, else the
ai-services-shared-env sops plane. Archive: $EMAIL_ARCHIVE_API.
"""
import argparse
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

MODEL = "sentence-transformers/all-minilm-l6-v2"
DIMS = 384
COLLECTION = "fleet"
NS = uuid.UUID("6f1c2a7e-3c51-4b4f-9f3a-qdrantfleet00".replace("qdrantfleet00", "a1b2c3d4e5f6"))
CHUNK_WORDS = 200
STATE_DIR = Path.home() / ".local/state/qdrant-fleet"
VAULT = Path.home() / "vaults/personal"
NIXCONFIG = Path.home() / "Documents/nixconfig"
ARCHIVE_DEFAULT = "https://delphi.cloudforest-kardashev.ts.net:8450"


def _scan_env_lines(lines, key, url):
    for line in lines:
        line = line.strip()
        if line.startswith("QDRANT_API_KEY="):
            key = key or line.split("=", 1)[1].strip()
        elif line.startswith("QDRANT_URL="):
            url = url or line.split("=", 1)[1].strip()
    return key, url


def load_creds():
    key = os.environ.get("QDRANT_API_KEY")
    url = os.environ.get("QDRANT_URL")
    if not (key and url):
        plane = Path("/run/secrets/ai-services-shared-env")
        if plane.exists():
            key, url = _scan_env_lines(plane.read_text().splitlines(), key, url)
    if not (key and url):
        # Last resort: decrypt the repo plane in memory — encrypted at rest
        # everywhere, never written to a plaintext file. Needs sops + the host
        # age key; the failure below names exactly that.
        import shutil
        import subprocess

        sops = shutil.which("sops")
        plane_file = NIXCONFIG / "modules/secrets.yaml"
        if sops and plane_file.exists():
            try:
                out = subprocess.run(
                    [sops, "-d", "--extract", '["ai-services-shared-env"]', str(plane_file)],
                    capture_output=True, text=True, timeout=30,
                )
                if out.returncode == 0:
                    key, url = _scan_env_lines(out.stdout.splitlines(), key, url)
            except (OSError, subprocess.TimeoutExpired):
                pass
    if not (key and url):
        sys.exit("qdrant-fleet: no credentials — set QDRANT_API_KEY/QDRANT_URL, or run on a host with the ai-services-shared-env plane / a sops age key")
    return url.rstrip("/"), key


def req(method, base, key, path, body=None, retries=4):
    url = base + path
    data = json.dumps(body).encode() if body is not None else None
    for attempt in range(retries):
        r = urllib.request.Request(url, data=data, method=method)
        r.add_header("api-key", key)
        r.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(r, timeout=120) as resp:
                return json.loads(resp.read() or b"{}")
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503) and attempt < retries - 1:
                time.sleep(2**attempt)
                continue
            detail = e.read()[:300].decode(errors="replace")
            sys.exit(f"qdrant-fleet: {method} {path} -> {e.code}: {detail}")
        except urllib.error.URLError:
            if attempt < retries - 1:
                time.sleep(2**attempt)
                continue
            raise
    return {}


def point_id(*parts):
    return str(uuid.uuid5(NS, ":".join(str(p) for p in parts)))


def chunk(text):
    words = text.split()
    if not words:
        return []
    return [" ".join(words[i : i + CHUNK_WORDS]) for i in range(0, len(words), CHUNK_WORDS)]


def clean_md(text):
    text = re.sub(r"```[^\n]*\n.*?```", " ", text, flags=re.S)
    text = re.sub(r"^---\n.*?---\n", " ", text, flags=re.S)
    text = re.sub(r"\[\[([^\]|]*\|)?", "", text)
    text = re.sub(r"\]\]", "", text)
    text = re.sub(r"[#*`>]", "", text)
    return re.sub(r"\s+", " ", text).strip()


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def load_state():
    p = STATE_DIR / "state.json"
    return json.loads(p.read_text()) if p.exists() else {"refs": {}}


def save_state(state):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    (STATE_DIR / "state.json").write_text(json.dumps(state, indent=1))


# --- sources ---------------------------------------------------------------
def src_notes():
    if not VAULT.exists():
        return
    skip = {"_archive", ".obsidian", "publish", ".git", ".venv"}
    for p in sorted(VAULT.rglob("*.md")):
        if any(part in skip for part in p.parts):
            continue
        try:
            text = clean_md(p.read_text(errors="replace"))
        except OSError:
            continue
        if len(text) < 80:
            continue
        yield {
            "ref": f"note:{p.relative_to(VAULT)}",
            "title": p.stem,
            "date": time.strftime("%Y-%m-%d", time.localtime(p.stat().st_mtime)),
            "text": f"{p.stem}. {text}",
            "source": "note",
        }


def src_nixconfig():
    if not NIXCONFIG.exists():
        return
    files = [NIXCONFIG / "AGENTS.md", NIXCONFIG / "MANUAL.md"]
    files += sorted((NIXCONFIG / "docs").glob("*.md")) if (NIXCONFIG / "docs").is_dir() else []
    skills = NIXCONFIG / ".agents/skills"
    if skills.is_dir():
        files += sorted(skills.glob("*/SKILL.md"))
    for p in files:
        if not p.exists():
            continue
        try:
            text = clean_md(p.read_text(errors="replace"))
        except OSError:
            continue
        if len(text) < 80:
            continue
        yield {
            "ref": f"nixconfig:{p.relative_to(NIXCONFIG)}",
            "title": p.stem,
            "date": time.strftime("%Y-%m-%d", time.localtime(p.stat().st_mtime)),
            "text": f"{p.stem}. {text}",
            "source": "nixconfig",
        }


def api_get(base, path):
    r = urllib.request.Request(base + path)
    with urllib.request.urlopen(r, timeout=60) as resp:
        return json.loads(resp.read() or b"[]")


def src_emails(limit):
    base = os.environ.get("EMAIL_ARCHIVE_API", ARCHIVE_DEFAULT).rstrip("/")
    try:
        envelopes = api_get(base, f"/api/list-emails?lim={limit}")
    except Exception as e:
        print(f"qdrant-fleet: email archive unreachable ({e}); skipping emails", file=sys.stderr)
        return
    for env in envelopes:
        mid = env.get("messageId")
        if not mid or not (env.get("bodyLength") or 0):
            continue
        yield {
            "ref": f"email:{mid}",
            "title": env.get("subject") or "(no subject)",
            "date": (env.get("sentAt") or "")[:10],
            "source": "email",
            "_mid": mid,
            "_api": base,
            "_envelope": env,
        }


def fill_email_body(item):
    rows = api_get(item["_api"], f"/api/message-body?messageId={urllib.parse.quote(item['_mid'], safe='')}")
    if not rows:
        return None
    row = rows[0]
    body = re.sub(r"\s+", " ", (row.get("bodyPlain") or "")).strip()
    if not body:
        return None
    item["text"] = f"{item['title']} — {item['_envelope'].get('sender', '')}. {body[:6000]}"
    return item


# --- commands --------------------------------------------------------------
def cmd_init(base, key):
    existing = req("GET", base, key, "/collections").get("result", {}).get("collections", [])
    if COLLECTION not in [c["name"] for c in existing]:
        req("PUT", base, key, f"/collections/{COLLECTION}", {"vectors": {"size": DIMS, "distance": "Cosine"}})
        print(f"created collection {COLLECTION} ({DIMS}d cosine)")
    for field in ("source", "date", "host", "subject", "timestamp", "authority",
                  "supersedes", "superseded_by", "hash"):
        req("PUT", base, key, f"/collections/{COLLECTION}/index", {"field_name": field, "field_schema": "keyword"})
    print("payload indexes: source, date, host, subject, timestamp, authority, supersedes, superseded_by, hash")


def iter_source(source, limit):
    if source in ("note", None):
        yield from src_notes()
    if source in ("nixconfig", None):
        yield from src_nixconfig()
    if source in ("email", None):
        yield from src_emails(limit or 20000)


def cmd_sync(base, key, args):
    state = load_state()
    refs = state["refs"]
    batch, queue_stats = [], {"new": 0, "same": 0, "gone": 0, "points": 0}
    seen = set()

    flushes = [0]

    def flush():
        if not batch:
            return
        body = {"points": batch[:]}
        req("PUT", base, key, f"/collections/{COLLECTION}/points?wait=true", body)
        queue_stats["points"] += len(batch)
        batch.clear()
        flushes[0] += 1
        if flushes[0] % 10 == 0:
            save_state(state)
        print(f"  upserted, total {queue_stats['points']} points, {queue_stats['new']} refs", file=sys.stderr)

    count = 0
    for item in iter_source(args.source, args.limit):
        if args.limit and item["source"] != "email" and count >= args.limit:
            break
        count += 1
        if item["source"] == "email":
            if fill_email_body(item) is None:
                continue
        text = item["text"]
        h = sha(text)
        ref = item["ref"]
        seen.add(ref)
        if refs.get(ref, {}).get("hash") == h:
            queue_stats["same"] += 1
            continue
        chunks = chunk(text)[:8]  # cap: past 1600 words the tail is noise for this corpus
        if not chunks:
            continue
        ids = []
        for ix, c in enumerate(chunks):
            pid = point_id(ref, ix)
            ids.append(pid)
            batch.append({
                "id": pid,
                "vector": {"text": c, "model": MODEL},
                "payload": {
                    "source": item["source"],
                    "ref": ref,
                    "title": item["title"][:200],
                    "date": item["date"],
                    "host": "delphi",
                    "subject": item["title"][:200],
                    "timestamp": item["date"],
                    "authority": "index",
                    "supersedes": "",
                    "superseded_by": "",
                    "hash": h,
                    "chunk": ix,
                    "text": c,
                },
            })
            if len(batch) >= args.batch:
                flush()
        old = refs.get(ref, {})
        stale = [i for i in old.get("ids", []) if i not in ids]
        if stale:
            req("POST", base, key, f"/collections/{COLLECTION}/points/delete", {"points": stale})
        refs[ref] = {"hash": h, "ids": ids, "source": item["source"]}
        queue_stats["new"] += 1
        if args.limit and queue_stats["new"] >= args.limit:
            break
    flush()

    # refs that vanished from the corpus leave the collection too
    for ref in [r for r in refs if r not in seen and (args.source is None or refs[r].get("source") == args.source)]:
        if refs[ref].get("ids"):
            req("POST", base, key, f"/collections/{COLLECTION}/points/delete", {"points": refs[ref]["ids"]})
        del refs[ref]
        queue_stats["gone"] += 1
    save_state(state)
    print(json.dumps({"synced": queue_stats["new"], "unchanged": queue_stats["same"], "removed": queue_stats["gone"], "points_written": queue_stats["points"]}))


def cmd_ask(base, key, args):
    query = {"query": {"text": args.query, "model": MODEL}, "limit": args.limit, "with_payload": True}
    if args.source:
        query["filter"] = {"must": [{"key": "source", "match": {"value": args.source}}]}
    res = req("POST", base, key, f"/collections/{COLLECTION}/points/query", query)
    points = res.get("result", {}).get("points", [])
    out = [
        {
            "score": round(p.get("score", 0), 4),
            "source": p["payload"]["source"],
            "title": p["payload"]["title"],
            "date": p["payload"].get("date", ""),
            "ref": p["payload"]["ref"],
            "text": p["payload"]["text"][:400],
        }
        for p in points
    ]
    print(json.dumps(out, indent=1, ensure_ascii=False))


def cmd_status(base, key):
    res = req("GET", base, key, f"/collections/{COLLECTION}")
    r = res.get("result", {})
    state = load_state()
    by_src = {}
    for v in state["refs"].values():
        by_src[v.get("source", "?")] = by_src.get(v.get("source", "?"), 0) + 1
    print(json.dumps({
        "points": r.get("points_count"),
        "status": r.get("status"),
        "state_refs": len(state["refs"]),
        "by_source": by_src,
    }))


def main():
    ap = argparse.ArgumentParser(prog="qdrant-fleet")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("init")
    sp = sub.add_parser("sync")
    sp.add_argument("--source", choices=["note", "nixconfig", "email"])
    sp.add_argument("--limit", type=int)
    sp.add_argument("--batch", type=int, default=24)
    sp = sub.add_parser("ask")
    sp.add_argument("query")
    sp.add_argument("--source", choices=["note", "nixconfig", "email"])
    sp.add_argument("--limit", type=int, default=5)
    sub.add_parser("status")
    args = ap.parse_args()

    base, key = load_creds()
    if args.cmd == "init":
        cmd_init(base, key)
    elif args.cmd == "sync":
        cmd_sync(base, key, args)
    elif args.cmd == "ask":
        cmd_ask(base, key, args)
    elif args.cmd == "status":
        cmd_status(base, key)


if __name__ == "__main__":
    main()
