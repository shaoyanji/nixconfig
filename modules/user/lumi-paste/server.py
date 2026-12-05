#!/usr/bin/env python3
"""lumi-paste — the OpenAPI contract in modules/user/lumi-paste/openapi.yaml is
the primary artifact; this process is its smallest honest implementation:
stdlib only, one table, one file, one port. Stdlib is not a compromise here —
on a 960 MiB host a framework is memory the user never reads."""
import json
import os
import secrets
import sqlite3
import sys
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 65536
MAX_TITLE = 200
ID_ALPHABET = "abcdefghjkmnpqrstuvwxyz234567"
DB_PATH = os.environ.get("PASTE_DB", os.path.expanduser("~/.local/state/lumi-paste/pastes.sqlite"))
TOKEN_FILE = os.environ.get("PASTE_TOKEN_FILE", "")
SPEC_FILE = os.environ.get("PASTE_SPEC", "")


def load_token():
    try:
        with open(TOKEN_FILE) as f:
            return f.read().strip()
    except OSError:
        return ""


def connect():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    db = sqlite3.connect(DB_PATH)
    db.execute(
        "CREATE TABLE IF NOT EXISTS pastes ("
        "id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',"
        "content TEXT NOT NULL, created_at TEXT NOT NULL)"
    )
    return db


def now():
    return datetime.now(timezone.utc).isoformat()


def new_id(db):
    for _ in range(20):
        pid = "".join(secrets.choice(ID_ALPHABET) for _ in range(8))
        if not db.execute("SELECT 1 FROM pastes WHERE id=?", (pid,)).fetchone():
            return pid
    raise RuntimeError("id space exhausted")


TOKEN = load_token()
if not TOKEN:
    print("lumi-paste: no readable token file, refusing to start unauthenticated", file=sys.stderr)
    sys.exit(1)


class Handler(BaseHTTPRequestHandler):
    server_version = "lumi-paste/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # journald reads stdout; keep the access line token-free by construction
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def _send(self, code, obj=None, headers=None, raw=None, ctype="application/json"):
        body = raw if raw is not None else (json.dumps(obj).encode() if obj is not None else b"")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _err(self, code, msg, headers=None):
        self._send(code, {"error": msg}, headers=headers)

    def _auth_ok(self):
        return self.headers.get("Authorization", "") == "Bearer " + TOKEN

    def _require_auth(self):
        if self._auth_ok():
            return True
        self._err(401, "missing or wrong bearer token", {"WWW-Authenticate": "Bearer"})
        return False

    def _read_json(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length > MAX_BODY + 1024:
            return None, 413
        raw = self.rfile.read(length) if length else b""
        try:
            return json.loads(raw or b"{}"), None
        except (ValueError, UnicodeDecodeError):
            return None, 400

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/v1/healthz":
            db = connect()
            count = db.execute("SELECT COUNT(*) FROM pastes").fetchone()[0]
            db.close()
            self._send(200, {"ok": True, "pastes": count,
                             "db_bytes": os.path.getsize(DB_PATH) if os.path.exists(DB_PATH) else 0})
            return
        if path == "/v1/openapi.yaml":
            try:
                with open(SPEC_FILE, "rb") as f:
                    self._send(200, raw=f.read(), ctype="application/yaml")
            except OSError:
                self._err(404, "spec not served on this host")
            return
        if not self._require_auth():
            return
        if path == "/v1/pastes":
            limit = 20
            if "limit=" in self.path:
                try:
                    limit = max(1, min(100, int(self.path.split("limit=")[1].split("&")[0])))
                except ValueError:
                    pass
            db = connect()
            rows = db.execute(
                "SELECT id, title, LENGTH(content), created_at FROM pastes ORDER BY created_at DESC LIMIT ?",
                (limit,)).fetchall()
            db.close()
            self._send(200, {"pastes": [
                {"id": r[0], "title": r[1], "bytes": r[2], "created_at": r[3]} for r in rows]})
            return
        if path.startswith("/v1/pastes/"):
            pid = path.rsplit("/", 1)[-1]
            db = connect()
            row = db.execute("SELECT id, title, content, created_at FROM pastes WHERE id=?", (pid,)).fetchone()
            db.close()
            if not row:
                self._err(404, "no paste with that id")
                return
            self._send(200, {"id": row[0], "title": row[1], "bytes": len(row[2].encode()),
                             "created_at": row[3], "content": row[2]})
            return
        self._err(404, "no such path")

    def do_POST(self):
        body, err = self._read_json()
        if self.path.split("?", 1)[0] != "/v1/pastes":
            self._err(404, "no such path")
            return
        if not self._require_auth():
            return
        if err == 413:
            # the oversized body was never consumed — the only safe answer on a
            # reused connection is to close it after responding.
            self.close_connection = True
            self._err(413, "body beyond the 64 KiB request ceiling")
            return
        if err:
            self._err(400, "malformed JSON")
            return
        content = body.get("content")
        if not isinstance(content, str) or not content:
            self._err(400, "content is required and must be a string")
            return
        if len(content.encode()) > MAX_BODY:
            self._err(413, "content beyond the 64 KiB ceiling")
            return
        title = body.get("title") or ""
        if not isinstance(title, str) or len(title) > MAX_TITLE:
            self._err(400, "title must be a string of at most 200 characters")
            return
        db = connect()
        pid = new_id(db)
        ts = now()
        db.execute("INSERT INTO pastes (id, title, content, created_at) VALUES (?,?,?,?)",
                   (pid, title, content, ts))
        db.commit()
        db.close()
        self._send(201, {"id": pid, "created_at": ts, "bytes": len(content.encode())},
                   headers={"Location": "/v1/pastes/" + pid})

    def do_DELETE(self):
        path = self.path.split("?", 1)[0]
        if not path.startswith("/v1/pastes/"):
            self._err(404, "no such path")
            return
        if not self._require_auth():
            return
        pid = path.rsplit("/", 1)[-1]
        db = connect()
        db.execute("DELETE FROM pastes WHERE id=?", (pid,))
        db.commit()
        db.close()
        self._send(204)

    def do_PUT(self):
        self._err(405, "method not allowed", {"Allow": "GET, POST, DELETE"})

    def do_PATCH(self):
        self._err(405, "method not allowed", {"Allow": "GET, POST, DELETE"})


if __name__ == "__main__":
    connect().close()
    ThreadingHTTPServer(("127.0.0.1", 8082), Handler).serve_forever()
