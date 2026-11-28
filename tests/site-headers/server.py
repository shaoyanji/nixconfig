#!/usr/bin/env python3
"""A local stand-in for Pages, so the headers gate can be fired off production.

MODE=stale is the state the gate was written for: Pages' four-hour browser
default (public, max-age=14400) on a CV the build publishes as
max-age=0, must-revalidate, so a recruiter who loaded the page before a deploy
keeps reading the old PDF. MODE=current applies what the build declares.

MODE=partial applies the declared cache policy to everything, but serves one CV
as HTML: under a wildcard rule the gate used to read a single sampled file, so a
build whose second CV downloads as a page was green. `/cv-de.pdf` is that sample
— lexicographically first — and `/cv.pdf` is the file a reader clicks.

MODE=prefix applies `max-age=6000` where the build declares `max-age=600`: the
declared value is a substring of the live one, so a text match called the drift
applied.

Binds :0 and prints the chosen port, so two cases never collide on a port.
"""
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

MODE = os.environ.get("MODE", "stale")
NOT_A_PDF = "/cv.pdf"
CACHE = {
    "stale": "public, max-age=14400",
    "current": "public, max-age=0, must-revalidate",
    "partial": "public, max-age=0, must-revalidate",
    # A policy a substring check reads as the declared one: `max-age=600` is a
    # prefix of this, and matching text instead of directives made the longer
    # cache look like the shorter one.
    "prefix": "public, max-age=6000",
}[MODE]


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        pdf = self.path.endswith(".pdf")
        if MODE == "partial" and self.path.split("?", 1)[0] == NOT_A_PDF:
            pdf = False
        body = b"%PDF-1.4 fixture\n" if pdf else b"ok\n"
        self.send_response(200)
        self.send_header(
            "Content-Type",
            "application/pdf" if pdf else "text/html; charset=utf-8",
        )
        self.send_header("Cache-Control", CACHE)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


if __name__ == "__main__":
    server = HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_port, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        sys.exit(0)
