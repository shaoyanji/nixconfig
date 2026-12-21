#!/usr/bin/env bash
# mcp-loopcv.sh — MCP JSON-RPC client for the LoopCV server (streamable HTTP).
# usage: mcp-loopcv.sh <method> [params-json]
#   methods: initialize | tools/list | tools/call
#   tools/call params: {"name": "<tool>", "arguments": { ... }}
# Reads LOOPCV.API.KEY from sops apikeys. Never prints the key.
set -euo pipefail
cd ~/Documents/nixconfig
# Resolve the secrets plane through the one sanctioned helper (never spell a path).
source scripts/task/lib/paths.sh

method=${1:-tools/list}
if [ $# -ge 2 ]; then params=$2; else params='{}'; fi

apikeys=$(apikeys_file) || { echo "mcp-loopcv: apikeys plane unresolved" >&2; exit 1; }
key=$(secret_get '["LOOPCV"]["API"]["KEY"]' "$apikeys") || { echo "mcp-loopcv: cannot decrypt apikeys plane" >&2; exit 1; }
[ -n "$key" ] && [ "$key" != "null" ] || { echo "mcp-loopcv: no LOOPCV.API.KEY" >&2; exit 1; }

URL=https://api.loopcv.com/mcp
CT="Content-Type: application/json"
AC="Accept: application/json, text/event-stream"
auth="Authorization: Bearer $key"

rpc() {
  local body=$1 sid=${2:-}
  local args=(-s -m 25 -X POST "$URL" -H "$CT" -H "$AC" -H "$auth" --data-binary "$body")
  [ -n "$sid" ] && args+=(-H "MCP-Session-Id: $sid")
  printf '%s' "$body" | curl "${args[@]}"
}

extract() {
  python3 -c '
import sys, json
data = sys.stdin.read()
for line in data.splitlines():
    if line.startswith("data:"):
        payload = line[5:].strip()
        if not payload or payload == "[]":
            continue
        try:
            obj = json.loads(payload)
        except Exception:
            continue
        if isinstance(obj, dict) and ("result" in obj or "error" in obj):
            print(json.dumps(obj))
            break
'
}

init_body=$(jq -cn '{jsonrpc:"2.0",id:0,method:"initialize",params:{protocolVersion:"2024-11-05",capabilities:{},clientInfo:{name:"loopcv-cli",version:"1.0"}}}')
init_resp=$(rpc "$init_body")
session=$(printf '%s' "$init_resp" | grep -oi 'MCP-Session-Id: [a-f0-9-]*' | head -1 | awk '{print $2}' || true)

case "$method" in
  initialize) printf '%s' "$init_resp" | extract; exit 0 ;;
  tools/list) body=$(jq -cn --argjson p "$params" '{jsonrpc:"2.0",id:1,method:"tools/list",params:$p}') ;;
  tools/call) body=$(jq -cn --argjson p "$params" '{jsonrpc:"2.0",id:1,method:"tools/call",params:$p}') ;;
  *)           body=$(jq -cn --arg m "$method" --argjson p "$params" '{jsonrpc:"2.0",id:1,method:$m,params:$p}') ;;
esac

resp=$(rpc "$body" "${session:-}")
printf '%s' "$resp" | extract
