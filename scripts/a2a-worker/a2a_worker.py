#!/usr/bin/env python3
"""A2A coding-handoff worker: a small, deterministic A2A v1.0 peer (stdlib only).

It is not an LLM agent. It accepts one kind of task, a coding handoff, checks the
envelope, cuts a git worktree for it, starts a coding agent in a tmux window through
launch.sh and answers at once with a Task artifact naming the xs link where the
result will be posted. No endpoint, method or envelope field runs a command of the
caller's choosing: the only subprocesses are `git worktree add`, launch.sh and the
xs poster, each started with an argv list and values that passed a strict pattern.

Wire format follows upstream hermes-agent plugins/platforms/a2a/protocol.py:
JSON-RPC 2.0 on POST /, SendMessage (alias message/send) answered with the v1.0
SendMessageResponse oneof {"task": ...}, GetTask (alias tasks/get), a public Agent
Card at /.well-known/agent-card.json, bearer auth on POST.

Environment (the bearer tokens come from an EnvironmentFile, never a flag):
  A2A_WORKER_TOKENS   name:token,name:token   required, refuse to start without
  AGENT_TURNS_TOKEN   forwarded to the xs poster and launcher only
  A2A_HOST / A2A_PORT bind address (default 127.0.0.1) and port (default 9900, 0 = any)
  A2A_PUBLIC_URL      url advertised in the card (default http://HOST:PORT)
  A2A_AGENT_NAME      card name (default a2a-worker)
  A2A_WORKER_REPOS    name=/abs/path,name=/abs/path   the only repos a task may name
  A2A_WORKER_LANES    optional comma list restricting the lane field
  A2A_WORKER_STATE    state dir: worktrees/, briefs/, subjects.json (default ~/.local/state/a2a-worker)
  A2A_WORKER_LAUNCH   launcher script (default launch.sh beside this file)
  A2A_WORKER_XS_CMD   executable that posts one xs turn from env (SUBJECT, ACTION, OUTCOME ...)
  A2A_WORKER_CLEANUP_TIMEOUT   seconds allowed per git call when removing a failed launch (default 30)
Prints one line `a2a-worker listening http://HOST:PORT` on stdout when ready.
"""
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import threading
import time
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

VERSIONS = {"1.0", "1.0.0"}
MAX_BODY = 64 * 1024
SKILL_ID = "coding-handoff"
S_WORKING = "TASK_STATE_WORKING"
S_FAILED = "TASK_STATE_FAILED"
S_SUBMITTED = "TASK_STATE_SUBMITTED"
CONTROL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")

SUBJECT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}:[A-Za-z0-9][A-Za-z0-9._-]{0,95}$")
REPO_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
BASE_RE = re.compile(r"^[A-Za-z0-9._/][A-Za-z0-9._/-]{0,127}$")
LANE_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,31}$")
LOCK_HEAD_RE = re.compile(r"(?mi)^[ \t]*REQUIREMENTS LOCK\b")
LOCK_ITEM_RE = re.compile(r"(?mi)^[ \t]*[-*]?[ \t]*(count|naming|style|subject|publish)[ \t]*:")
HEADER_RE = re.compile(r"(?mi)^[ \t]*(subject|repo|base|lane)[ \t]*:[ \t]*(\S.*?)[ \t]*$")
INLINE_SUBJECT_RE = re.compile(r"(?i)\bsubject:[ \t]*([A-Za-z0-9._-]+:[A-Za-z0-9._-]+)")


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def log(msg):
    sys.stderr.write("a2a-worker: %s\n" % msg)
    sys.stderr.flush()


class Refused(Exception):
    """The envelope is not acceptable; the message is returned to the caller."""

    def __init__(self, msg, subject=""):
        super().__init__(msg)
        self.subject = subject


def parse_tokens(raw):
    out = []
    for item in (raw or "").split(","):
        item = item.strip()
        if not item:
            continue
        name, sep, tok = item.partition(":")
        if sep and name.strip() and tok:
            out.append((name.strip(), tok))
    return out


def parse_repos(raw):
    out = {}
    for item in (raw or "").split(","):
        name, sep, path = item.strip().partition("=")
        if not sep:
            continue
        if REPO_RE.match(name) and os.path.isabs(path):
            out[name] = path
    return out


def slugify(subject):
    base = re.sub(r"[^a-z0-9]+", "-", subject.lower()).strip("-")[:40].strip("-") or "task"
    return "%s-%s" % (base, hashlib.sha1(subject.encode()).hexdigest()[:6])


def text_part(text):
    return {"text": text, "mediaType": "text/plain"}


def build_task(task_id, context_id, state, text):
    msg = {"role": "ROLE_AGENT", "parts": [text_part(text)], "messageId": uuid.uuid4().hex, "contextId": context_id}
    return {
        "id": task_id,
        "contextId": context_id,
        "status": {"state": state, "timestamp": now_iso(), "message": msg},
        "artifacts": [{"artifactId": uuid.uuid4().hex, "parts": [text_part(text)]}],
    }


class Store:
    """subject -> record, persisted as JSON so dedupe survives a restart."""

    def __init__(self, path):
        self.path = Path(path)
        self.lock = threading.Lock()
        self.data = {}
        try:
            self.data = json.loads(self.path.read_text())
        except (OSError, ValueError):
            self.data = {}

    def _save(self):
        tmp = self.path.with_name(self.path.name + ".tmp")
        tmp.write_text(json.dumps(self.data, sort_keys=True))
        os.chmod(tmp, 0o600)
        os.replace(tmp, self.path)

    def reserve(self, subject, rec):
        """Return (existing, True, None) when the subject is live, else store rec.

        A record in the failed state does not block a retry: it is replaced and
        returned as the third item so the caller can reuse its leftovers.
        """
        with self.lock:
            prior = self.data.get(subject)
            if prior is not None and prior.get("state") != S_FAILED:
                return prior, True, None
            self.data[subject] = rec
            self._save()
            return rec, False, prior

    def interrupted(self):
        """Mark records left in the submitted (launching) state by a crash as failed."""
        with self.lock:
            changed = False
            for subj, rec in self.data.items():
                if rec.get("state") == S_SUBMITTED:
                    rec["state"] = S_FAILED
                    rec["ack"] = "subject=%s xs=xs:%s state=failed reason=worker restarted during launch" % (subj, subj)
                    changed = True
            if changed:
                self._save()

    def update(self, subject, **kw):
        with self.lock:
            if subject in self.data:
                self.data[subject].update(kw)
                self._save()

    def find(self, key):
        with self.lock:
            for subj, rec in self.data.items():
                if key in (subj, rec.get("taskId")):
                    return dict(rec)
        return None


class Worker:
    def __init__(self, env):
        self.tokens = parse_tokens(env.get("A2A_WORKER_TOKENS", ""))
        if not self.tokens:
            raise SystemExit("a2a-worker: A2A_WORKER_TOKENS (name:token,...) is required; refusing to start")
        self.name = env.get("A2A_AGENT_NAME", "a2a-worker")
        self.repos = parse_repos(env.get("A2A_WORKER_REPOS", ""))
        lanes = [x.strip() for x in env.get("A2A_WORKER_LANES", "").split(",") if x.strip()]
        self.lanes = [x for x in lanes if LANE_RE.match(x)]
        if lanes and not self.lanes:
            raise SystemExit("a2a-worker: A2A_WORKER_LANES is set but no entry is a valid lane name; refusing to start")
        self.lane_locks = {}
        self.lane_locks_guard = threading.Lock()
        here = Path(__file__).resolve().parent
        self.launch = env.get("A2A_WORKER_LAUNCH", str(here / "launch.sh"))
        self.report = env.get("A2A_WORKER_REPORT", str(here / "report.sh"))
        self.xs_cmd = env.get("A2A_WORKER_XS_CMD", "")
        self.state_dir = Path(env.get("A2A_WORKER_STATE") or os.path.expanduser("~/.local/state/a2a-worker"))
        for sub in ("worktrees", "briefs"):
            (self.state_dir / sub).mkdir(parents=True, exist_ok=True)
        os.chmod(self.state_dir, 0o700)
        self.store = Store(self.state_dir / "subjects.json")
        self.store.interrupted()
        self.public_url = env.get("A2A_PUBLIC_URL", "")
        try:
            self.cleanup_timeout = max(1, int(env.get("A2A_WORKER_CLEANUP_TIMEOUT", "30")))
        except ValueError:
            self.cleanup_timeout = 30
        # Environment handed to children: no bearer tokens, only what they need.
        self.child_env = {"PATH": env.get("PATH", "/usr/bin:/bin"), "HOME": env.get("HOME", str(self.state_dir)),
                          "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"}
        for key in ("AGENT_TURNS_TOKEN", "XS_TURNS_URL", "A2A_WORKER_AGENT_CMD", "A2A_WORKER_BOOT_WAIT",
                    "A2A_WORKER_DELIVER_DETACH", "A2A_WORKER_REPORT", "A2A_WORKER_XS_CMD", "TMUX_TMPDIR"):
            if env.get(key):
                self.child_env[key] = env[key]
        self.child_env["A2A_WORKER_REPORT"] = self.report
        self.child_env["A2A_WORKER_XS_CMD"] = self.xs_cmd

    # --- auth ---------------------------------------------------------------
    def authenticate(self, header):
        scheme, _, tok = (header or "").partition(" ")
        if scheme.lower() != "bearer" or not tok.strip():
            return None
        presented = tok.strip().encode()
        found = None
        for name, secret in self.tokens:
            if hmac.compare_digest(presented, secret.encode()):
                found = name
        return found

    # --- card ---------------------------------------------------------------
    def card(self):
        url = self.public_url
        return {
            "name": self.name,
            "description": "Coding handoff worker: accepts one task envelope, cuts a git worktree, "
                           "starts a coding agent in tmux and reports the result as an xs turn.",
            "url": url,
            "version": "1.0.0",
            "provider": {"organization": "nixconfig fleet", "url": url},
            "supportedInterfaces": [{"url": url, "protocolBinding": "JSONRPC", "protocolVersion": "1.0"}],
            "capabilities": {"streaming": False, "pushNotifications": False,
                             "stateTransitionHistory": False, "extendedAgentCard": False},
            "defaultInputModes": ["text/plain"], "defaultOutputModes": ["text/plain"],
            "securitySchemes": {"bearer": {"type": "http", "scheme": "bearer"}},
            "security": [{"bearer": []}],
            "skills": [{"id": SKILL_ID, "name": SKILL_ID,
                        "description": "Hand a bounded coding task to a worktree agent; the result comes back as an xs turn.",
                        "tags": ["coding", "handoff"]}],
        }

    # --- envelope -----------------------------------------------------------
    @staticmethod
    def message_text(params):
        msg = params.get("message") if isinstance(params, dict) else None
        parts = msg.get("parts") if isinstance(msg, dict) else None
        if not isinstance(parts, list):
            raise Refused("params.message.parts is required")
        texts = [p["text"] for p in parts if isinstance(p, dict) and isinstance(p.get("text"), str)]
        if not texts:
            raise Refused("message has no text part")
        return "\n".join(texts)

    @staticmethod
    def parse_envelope(text):
        """Return (fields, brief). JSON object (bare or in a fence) or `key: value` header lines."""
        candidates = [text.strip()]
        m = re.search(r"```(?:json)?[ \t]*\n(.*?)\n```", text, re.S)
        if m:
            candidates.append(m.group(1))
        for cand in candidates:
            if cand.startswith("{"):
                try:
                    obj = json.loads(cand)
                except ValueError:
                    continue
                if isinstance(obj, dict):
                    fields = {k: obj.get(k) for k in ("subject", "repo", "base", "lane")}
                    brief = obj.get("brief")
                    return fields, brief if isinstance(brief, str) else ""
        fields = {}
        for key, val in HEADER_RE.findall(text):
            fields.setdefault(key.lower(), val)
        if "subject" not in fields:
            m = INLINE_SUBJECT_RE.search(text)
            if m:
                fields["subject"] = m.group(1).rstrip(".")
        return fields, text

    def validate(self, text):
        fields, brief = self.parse_envelope(text)
        subject = fields.get("subject")
        subject = subject if isinstance(subject, str) else ""
        if not SUBJECT_RE.match(subject):
            raise Refused("subject must look like <repo>:<id> (letters, digits, . _ -)")
        repo = fields.get("repo") or subject.split(":", 1)[0]
        if not isinstance(repo, str) or repo not in self.repos:
            raise Refused("repo is not in this worker's allowlist", subject)
        base = fields.get("base")
        if not isinstance(base, str) or not BASE_RE.match(base) or ".." in base or "//" in base \
                or base.endswith("/") or base.endswith(".lock"):
            raise Refused("base must be a branch or ref name (A-Za-z0-9._/-, no leading dash)", subject)
        lane = fields.get("lane")
        if not isinstance(lane, str) or not LANE_RE.match(lane) or (self.lanes and lane not in self.lanes):
            raise Refused("lane must match ^[a-z0-9-]{1,32}$ and be allowed here", subject)
        if not isinstance(brief, str) or not LOCK_HEAD_RE.search(brief) or not LOCK_ITEM_RE.search(brief):
            raise Refused("brief must carry a REQUIREMENTS LOCK block (count, naming, style, subject, publish)", subject)
        return subject, repo, base, lane, brief

    # --- side effects -------------------------------------------------------
    def run(self, argv, timeout, stdin=None):
        return subprocess.run(argv, stdin=subprocess.DEVNULL if stdin is None else None, input=stdin,
                              capture_output=True, text=True, timeout=timeout, env=self.child_env, shell=False)

    def xs_claim(self, subject, outcome, action, extra=None):
        if not self.xs_cmd:
            return
        env = dict(self.child_env)
        env.update({"SUBJECT": subject, "ACTION": action, "OUTCOME": outcome, "SOURCE": self.name,
                    "RATIONALE": "a2a worker dispatch"})
        env.update(extra or {})

        def post():
            try:
                subprocess.run([self.xs_cmd], stdin=subprocess.DEVNULL, capture_output=True, timeout=10,
                               env=env, shell=False)
            except (OSError, subprocess.SubprocessError) as exc:
                log("xs post failed: %s" % exc)

        t = threading.Thread(target=post, daemon=True)
        t.start()
        t.join(1.5)

    def lane_lock(self, lane):
        with self.lane_locks_guard:
            return self.lane_locks.setdefault(lane, threading.Lock())

    def cleanup(self, repo, wt_path, branch):
        """Remove the worktree and branch this attempt created, so a retry starts clean."""
        for argv in (["worktree", "remove", "--force", str(wt_path)], ["worktree", "prune"], ["branch", "-D", branch]):
            try:
                res = self.run(["git", "-C", self.repos[repo]] + argv, self.cleanup_timeout)
                if res.returncode != 0:
                    log("cleanup: git %s exited %d: %s" % (argv[0], res.returncode, res.stderr.strip()[:200]))
            except (OSError, subprocess.SubprocessError) as exc:
                log("cleanup: git %s failed: %s" % (argv[0], exc))

    def ack_text(self, subject, branch, wt_name, state):
        return "subject=%s xs=xs:%s branch=%s worktree=%s state=%s" % (subject, subject, branch, wt_name, state)

    def handle_send(self, params):
        text = self.message_text(params)
        subject, repo, base, lane, brief = self.validate(text)
        slug = slugify(subject)
        branch = "a2a/%s/%s" % (lane, slug)
        wt_name = "%s-%s" % (lane, slug)
        task_id = "task-" + hashlib.sha1(subject.encode()).hexdigest()[:16]
        ctx = "ctx-" + hashlib.sha256(("a2a\0" + subject).encode()).hexdigest()[:16]
        rec = {"taskId": task_id, "contextId": ctx, "state": S_SUBMITTED, "lane": lane, "repo": repo,
               "branch": branch, "worktree": wt_name, "ack": self.ack_text(subject, branch, wt_name, "launching")}
        existing, dup, prior = self.store.reserve(subject, rec)
        if dup:
            return build_task(existing["taskId"], existing["contextId"], existing["state"], existing["ack"])

        wt_path = self.state_dir / "worktrees" / wt_name
        brief_file = self.state_dir / "briefs" / (slug + ".md")
        created = False
        try:
            footer = ("\n\nWORKER CONTEXT\nsubject: %s\nbranch: %s\nbase: %s\nWork only in this worktree and commit "
                      "on this branch. When finished run `bash %s %s done` (or `failed`) with BRANCH, COMMITS "
                      "and GATE set in the environment.\n") % (subject, branch, base, self.report, subject)
            clean = CONTROL_RE.sub("", brief.replace("\r\n", "\n").replace("\r", "\n"))
            fd = os.open(str(brief_file), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as fh:
                fh.write(clean.rstrip() + footer)
            if prior is None or not wt_path.is_dir():
                git = self.run(["git", "-C", self.repos[repo], "worktree", "add", "-b", branch, str(wt_path), base], 30)
                if git.returncode != 0:
                    raise RuntimeError("git worktree add failed: " + (git.stderr.strip().splitlines() or ["?"])[-1][:200])
                created = True
            self.xs_claim(subject, "in_progress", "a2a worker accepted %s on %s" % (subject, branch), {"BRANCH": branch})
            with self.lane_lock(lane):
                launch = self.run(["bash", self.launch, lane, wt_name, str(wt_path), str(brief_file)], 20)
            if launch.returncode != 0:
                raise RuntimeError("launch failed: " + (launch.stderr.strip().splitlines() or ["?"])[-1][:200])
        except Exception as exc:
            if created:
                self.cleanup(repo, wt_path, branch)
            fail = "subject=%s xs=xs:%s state=failed reason=%s" % (subject, subject, exc)
            self.store.update(subject, state=S_FAILED, ack=fail)
            self.xs_claim(subject, "failed: launch error", "a2a worker could not start %s" % subject)
            return build_task(task_id, ctx, S_FAILED, fail)
        working = self.ack_text(subject, branch, wt_name, "working")
        self.store.update(subject, state=S_WORKING, ack=working)
        return build_task(task_id, ctx, S_WORKING, working)

    def handle_get(self, params):
        key = params.get("id") if isinstance(params, dict) else None
        rec = self.store.find(key) if isinstance(key, str) else None
        if rec is None:
            return None
        return build_task(rec["taskId"], rec["contextId"], rec["state"], rec["ack"])


def make_handler(worker):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        timeout = 10
        server_version = "a2a-worker"

        def log_message(self, fmt, *args):
            log("%s %s" % (self.address_string(), fmt % args))

        def send_json(self, code, obj, headers=None):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def rpc_error(self, code, rid, num, msg):
            self.send_json(code, {"jsonrpc": "2.0", "id": rid, "error": {"code": num, "message": msg}})

        def do_GET(self):
            path = self.path.split("?", 1)[0]
            if path in ("/.well-known/agent-card.json", "/.well-known/agent.json"):
                self.send_json(200, worker.card())
            elif path == "/health":
                self.send_json(200, {"status": "ok", "name": worker.name})
            else:
                self.send_json(404, {"error": "not found"})

        def do_POST(self):
            # An early refusal leaves the body unread, so the connection must not be reused.
            self.close_connection = True
            if worker.authenticate(self.headers.get("Authorization")) is None:
                self.send_json(401, {"error": "unauthorized"}, {"WWW-Authenticate": "Bearer"})
                return
            if self.path.split("?", 1)[0] != "/":
                self.send_json(404, {"error": "not found"})
                return
            ver = self.headers.get("A2A-Version")
            if ver is not None and ver.strip() not in VERSIONS:
                self.rpc_error(400, None, -32009, "unsupported A2A-Version %s" % ver.strip()[:20])
                return
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                self.rpc_error(411, None, -32600, "Content-Length required")
                return
            if length < 0 or length > MAX_BODY:
                self.close_connection = True
                self.rpc_error(413, None, -32600, "body over %d bytes" % MAX_BODY)
                return
            raw = self.rfile.read(length)
            self.close_connection = False
            try:
                req = json.loads(raw)
            except ValueError:
                self.rpc_error(400, None, -32700, "parse error")
                return
            if not isinstance(req, dict) or not isinstance(req.get("method"), str):
                self.rpc_error(400, None, -32600, "invalid request")
                return
            rid, method = req.get("id"), req["method"]
            params = req.get("params") if isinstance(req.get("params"), dict) else {}
            if method in ("SendMessage", "message/send"):
                try:
                    task = worker.handle_send(params)
                except Refused as exc:
                    subj = exc.subject
                    text = "state=refused reason=%s" % exc
                    if subj:
                        text = "subject=%s xs=xs:%s %s" % (subj, subj, text)
                    task = build_task("task-refused-" + uuid.uuid4().hex[:12], "ctx-" + uuid.uuid4().hex[:12],
                                      S_FAILED, text)
                self.send_json(200, {"jsonrpc": "2.0", "id": rid, "result": {"task": task}})
            elif method in ("GetTask", "tasks/get"):
                task = worker.handle_get(params)
                if task is None:
                    self.rpc_error(200, rid, -32001, "task not found")
                else:
                    self.send_json(200, {"jsonrpc": "2.0", "id": rid, "result": task})
            else:
                self.rpc_error(200, rid, -32601, "method not found")

    return Handler


def main():
    env = dict(os.environ)
    worker = Worker(env)
    host = env.get("A2A_HOST", "127.0.0.1")
    port = int(env.get("A2A_PORT", "9900"))
    server = ThreadingHTTPServer((host, port), make_handler(worker))
    server.daemon_threads = True
    real = server.server_address[1]
    if not worker.public_url:
        worker.public_url = "http://%s:%d" % (host, real)
    sys.stdout.write("a2a-worker listening http://%s:%d\n" % (host, real))
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
