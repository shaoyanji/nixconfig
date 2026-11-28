#!/usr/bin/env python3
"""Loopback stand-in for the fetch broker's one door.

Answers what a healthy :8469 door answers — `/healthz` with `{"ok":true}`, and
`POST /v1/fetch` with a response naming the lane it was asked for. MODE picks
the drift the fixture wants to see:

  ok          a lane leaves by the lane it was named for
  fallback    the bulk request comes back `upstream_lane: us`, `fallback: true`
  no-fetch    the door serves healthz but not /v1/fetch (a wrong upstream)
  bad-health  healthz answers, and says the broker is not ok

No upstream, no tailnet: the fixture asks only what the door reports.
"""
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

MODE = os.environ.get("MODE", "ok")


class Door(BaseHTTPRequestHandler):
    def _json(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/healthz"):
            self._json(200, {"ok": MODE != "bad-health"})
            return
        self._json(200, {"service": "fetch-broker"})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n)
        if MODE == "no-fetch" or not self.path.startswith("/v1/fetch"):
            self._json(404, {"error": "not found"})
            return
        try:
            req = json.loads(raw or b"{}")
        except ValueError:
            self._json(400, {"error": "bad json"})
            return
        lane = req.get("lane") or "bulk"
        out = {
            "url": req.get("url"),
            "lane": lane,
            "upstream_lane": lane,
            "want": req.get("want"),
            "status": 200,
            "body_bytes": 24,
            "body": "<!doctype html><title>door</title>",
            "fallback": False,
        }
        if MODE == "fallback":
            out["upstream_lane"] = "us"
            out["fallback"] = True
        self._json(200, out)

    def log_message(self, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), Door)
print(server.server_address[1], flush=True)
server.serve_forever()
