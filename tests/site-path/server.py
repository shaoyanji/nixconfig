#!/usr/bin/env python3
"""Loopback vhost stand-in for the checks:site:path fixture.

Serves one page carrying `X-Site-Path: <value>`, where the value is either a
store path handed in on the command line or `-` for a response with no header
at all (the generation that predates the header). The port is printed on stdout
so the caller can bind :0 and never race another test.
"""
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

value = sys.argv[1] if len(sys.argv) > 1 else "-"


class StandIn(BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"<!doctype html><title>site-path stand-in</title>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        if value != "-":
            self.send_header("X-Site-Path", value)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), StandIn)
print(server.server_address[1], flush=True)
server.serve_forever()
