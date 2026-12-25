#!/usr/bin/env bash
# mcp-call.sh — call a server in the local MCP dump (~/.config/mcp/servers.json).
#   mcp-call.sh <server-name> <method> [params-json]
# Methods: initialize | tools/list | tools/call. For tools/call the params JSON
# is the MCP tool call params: {"name": "<tool>", "arguments": {...}}.
# Reads url + Authorization from the dump; never prints the key. Handles the
# MCP session handshake (initialize -> MCP-Session-Id -> subsequent calls).
set -euo pipefail

DUMP=${MCP_DUMP:-$HOME/.config/mcp/servers.json}
SERVER=${1:?usage: mcp-call.sh <server> <method> [params]}
METHOD=${2:?method}
PARAMS=${3:-}

[ -f "$DUMP" ] || { echo "mcp-call: no dump at $DUMP (run the deploy/setup)" >&2; exit 1; }

# Read url+auth from the JSON dump. Prefer python3 (present on all hosts incl. NixOS
# vera which lacks yq); fall back to yq. Never prints the key.
read_dump() {
  python3 - "$DUMP" "$SERVER" <<'PY'
import json,sys
dump,srv=sys.argv[1],sys.argv[2]
try: d=json.load(open(dump))
except Exception as e: print(f"mcp-call: bad dump: {e}",file=sys.stderr); sys.exit(1)
srv=d.get("mcpServers",{}).get(srv)
if not srv: print(f"mcp-call: server '{srv}' not in dump",file=sys.stderr); sys.exit(1)
url=srv.get("url","")
auth=(srv.get("headers") or {}).get("Authorization","")
if not url: print("mcp-call: no url",file=sys.stderr); sys.exit(1)
if not auth: print("mcp-call: no Authorization",file=sys.stderr); sys.exit(1)
print(url); print(auth)
PY
}
# Keep the dump-derived url + Authorization in memory only. The previous version
# wrote both to a predictable path under the world-writable /tmp with the caller's
# umask (044 by default), so another local user could read the header or
# pre-create the file; no temp file now means nothing to leak or clean up.
dump_out=$(read_dump) || exit 1
url=$(printf '%s\n' "$dump_out" | sed -n '1p')
auth=$(printf '%s\n' "$dump_out" | sed -n '2p')

rpc() {
  local body=$1 sid=${2:-}
  local args=(-s -m 25 -X POST "$url" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -H "Authorization: $auth" --data-binary "$body")
  [ -n "$sid" ] && args+=(-H "MCP-Session-Id: $sid")
  curl "${args[@]}"
}
extract() {
  python3 -c '
import sys, json
data = sys.stdin.read()
for line in data.splitlines():
    if line.startswith("data:"):
        p = line[5:].strip()
        if not p or p == "[]": continue
        try: o = json.loads(p)
        except Exception: continue
        if isinstance(o, dict) and ("result" in o or "error" in o):
            print(json.dumps(o)); break
'
}

init_body=$(jq -cn '{jsonrpc:"2.0",id:0,method:"initialize",params:{protocolVersion:"2024-11-05",capabilities:{},clientInfo:{name:"mcp-call",version:"1.0"}}}')
init_resp=$(rpc "$init_body")
session=$(printf '%s' "$init_resp" | grep -oi 'MCP-Session-Id: [a-f0-9-]*' | head -1 | awk '{print $2}' || true)

# Default PARAMS separately — `${PARAMS:-{}}}` injects an extra brace into the JSON.
[ -n "${PARAMS:-}" ] || PARAMS='{}'

case "$METHOD" in
  initialize) printf '%s' "$init_resp" | extract; exit 0 ;;
  tools/list) body=$(jq -cn --argjson p "$PARAMS" '{jsonrpc:"2.0",id:1,method:"tools/list",params:$p}') ;;
  tools/call) body=$(jq -cn --argjson p "$PARAMS" '{jsonrpc:"2.0",id:1,method:"tools/call",params:$p}') ;;
  *) echo "mcp-call: unknown method $METHOD" >&2; exit 2 ;;
esac

resp=$(rpc "$body" "${session:-}")
printf '%s' "$resp" | extract