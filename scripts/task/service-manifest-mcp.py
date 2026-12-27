#!/usr/bin/env python3
"""Call one fleet-mcp `deploy` tool over loopback and print its JSON result.

Usage: service-manifest-mcp.py <tool> [key=value ...]

Loops back to http://127.0.0.1:8108/ (FLEET_MCP_URL overrides); a token is sent
in Authorization when FLEET_MCP_TOKEN is set. Boolean arguments dry_run and
confirm are parsed from true/false. Tool errors exit 1 with the message on
stderr, so a wrapper never pretends a refusal succeeded.
"""

import json
import os
import sys
import urllib.error
import urllib.request

BOOL_KEYS = {"dry_run", "confirm", "update_flake_lock"}


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: service-manifest-mcp.py <tool> [key=value ...]", file=sys.stderr)
        return 2
    tool = sys.argv[1]
    args = {}
    for raw in sys.argv[2:]:
        key, sep, val = raw.partition("=")
        if not sep:
            print(f"invalid argument {raw!r} (want key=value)", file=sys.stderr)
            return 2
        if key in BOOL_KEYS:
            args[key] = val.strip().lower() == "true"
        elif val != "":
            args[key] = val
    url = os.environ.get("FLEET_MCP_URL", "http://127.0.0.1:8108/")
    headers = {"Content-Type": "application/json", "User-Agent": "service-manifest-wrapper/1"}
    token = os.environ.get("FLEET_MCP_TOKEN", "")
    if token:
        headers["Authorization"] = "Bearer " + token
    payload = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {"name": tool, "arguments": args},
    }
    req = urllib.request.Request(url, data=json.dumps(payload).encode(), headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            body = json.loads(resp.read())
    except urllib.error.HTTPError as exc:
        print(f"service-manifest-mcp: HTTP {exc.code}: {exc.read()[:400]!r}", file=sys.stderr)
        return 1
    except Exception as exc:  # noqa: BLE001 - surface the transport error verbatim
        print(f"service-manifest-mcp: {exc}", file=sys.stderr)
        return 1
    if "error" in body:
        print(f"service-manifest-mcp: {body['error'].get('message', body['error'])}", file=sys.stderr)
        return 1
    result = body.get("result") or {}
    text = ""
    content = result.get("content") or []
    if content:
        text = content[0].get("text", "")
    if result.get("isError"):
        print(text, file=sys.stderr)
        return 1
    try:
        print(json.dumps(json.loads(text), indent=2, sort_keys=True))
    except Exception:
        print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
