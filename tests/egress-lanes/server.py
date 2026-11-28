#!/usr/bin/env python3
"""Loopback stand-in for one egress lane.

Answers 200 to every request, which is what a working forward proxy looks like to
a plain-HTTP probe: curl sends the absolute URL and the proxy returns the page.
No CONNECT, no upstream — the fixture asks only whether the lane answered.
"""
from http.server import BaseHTTPRequestHandler, HTTPServer


class StandIn(BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"<!doctype html><title>lane stand-in</title>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), StandIn)
print(server.server_address[1], flush=True)
server.serve_forever()
