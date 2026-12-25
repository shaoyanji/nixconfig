#!/usr/bin/env bash
# loopcv-setup.sh — idempotent setup + proof for the LoopCV MCP channel.
#
#   loopcv-setup.sh verify            # prove the channel works HERE (drift, key,
#                                    #   live tools/list, live create->results)
#   loopcv-setup.sh deploy HOST       # build a loopcv MCP dump, install it on
#                                    # HOST (ssh), and smoke-test there
#
# "verify" is the fix for the old brittleness: one command proves drift is clean,
# the key is present (never printed), and the server answers a real tool call and
# a real create->results cycle. Safe to re-run; never prints the key; never
# re-encrypts anything it does not need to.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# Resolve the secrets plane through the one sanctioned helper (never spell a path).
source scripts/task/lib/paths.sh

MODE=${1:-verify}
HOST=${2:-}

# One private 0700 directory per run, removed on exit. A fixed l1.json / d.out
# under the world-writable /tmp was predictable and clobberable.
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/loopcv-setup.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

fail=0
ok()  { printf '  \033[32mok\033[0m   %s\n' "$1"; }
no()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }
step(){ printf '\n== %s ==\n' "$1"; }

# Build a loopcv-only MCP dump (url + bearer) from the local sops key. Never prints it.
build_dump() {
  local apikeys key
  apikeys=$(apikeys_file) || { echo "loopcv-setup: apikeys plane unresolved" >&2; return 1; }
  key=$(secret_get '["LOOPCV"]["API"]["KEY"]' "$apikeys") || { echo "loopcv-setup: cannot decrypt apikeys plane" >&2; return 1; }
  [ -n "${key:-}" ] && [ "$key" != "null" ] || { echo "loopcv-setup: no LOOPCV.API.KEY in apikeys" >&2; return 1; }
  jq -cn --arg k "Bearer $key" '{mcpServers:{loopcv:{type:"http",url:"https://api.loopcv.com/mcp",headers:{Authorization:***'
}

# Run a local script-file on HOST with extra argv: plain ssh first, then tailscale ssh.
# Script on stdin (so the fallback gets a fresh copy), dump/client as positional args.
host_exec() {
  local host=$1 script=$2; shift 2
  if ssh -o StrictHostKeyChecking=no -o ConnectTimeout=8 "root@$host" bash -s -- "$@" < "$script" 2>/dev/null; then
    return 0
  fi
  tailscale ssh "root@$host" bash -s -- "$@" < "$script" 2>/dev/null
}

# Live smoke on THIS machine using the repo client (reads submodule apikeys).
local_smoke() {
  step "live smoke (this host)"
  if bash scripts/task/mcp-loopcv.sh tools/list >"$TMPD/l1.json" 2>&1; then
    grep -q 'create_job_search' "$TMPD/l1.json" && ok "tools/list returns create_job_search" || no "tools/list missing create_job_search"
  else no "tools/list failed"; cat "$TMPD/l1.json" | head -c 300; fi
  local sid
  sid=$(bash scripts/task/mcp-loopcv.sh tools/call '{"name":"create_job_search","arguments":{"title":"Senior Rust Engineer","location":"Germany","remote":true,"experience":"Senior"}}' 2>/dev/null \
        | python3 -c 'import sys,json; d=json.load(sys.stdin); t=json.loads(d["result"]["content"][0]["text"]); print(t.get("searchId",""))' 2>/dev/null || true)
  if [ -n "${sid:-}" ]; then ok "create_job_search -> $sid";
    else no "create_job_search failed"; fi
  if [ -n "${sid:-}" ]; then
    # parse the inner text JSON (it is double-escaped inside the MCP envelope)
    if bash scripts/task/mcp-loopcv.sh tools/call "{\"name\":\"get_job_results\",\"arguments\":{\"searchId\":\"$sid\",\"limit\":5}}" 2>/dev/null \
       | python3 -c 'import sys,json; d=json.load(sys.stdin); t=json.loads(d["result"]["content"][0]["text"]); assert "jobs" in t and "total" in t; print("ok")' 2>/dev/null; then ok "get_job_results returns jobs[]+total"
    else no "get_job_results failed"; fi
  fi
}

# Remote smoke on HOST: install dump+client, then tools/list + create->results there.
remote_smoke() {
  local host=$1 dump client
  step "deploy + smoke on $host"
  dump=$(build_dump) || { no "build dump"; return 1; }
  client=$(cat scripts/task/mcp-call.sh)
  # Install dump + client, then run a smoke via host_exec (plain ssh, then tailscale ssh).
  # ssh re-joins argv into a string the remote shell re-parses, which eats JSON
  # quotes — so pass base64 blobs and decode on the remote. Never the plaintext key.
  local remote_script b64dump b64client
  remote_script="$TMPD/remote.sh"
  b64dump=$(printf '%s' "$dump" | base64 | tr -d '\n')
  b64client=$(printf '%s' "$client" | base64 | tr -d '\n')
  cat > "$remote_script" <<'REMOTE'
set -uo pipefail
b64dump=$1; b64client=$2
mkdir -p "$HOME/.config/mcp"; chmod 700 "$HOME/.config/mcp"
printf '%s' "$b64dump" | base64 -d > "$HOME/.config/mcp/servers.json"; chmod 600 "$HOME/.config/mcp/servers.json"
printf '%s' "$b64client" | base64 -d > "$HOME/mcp-call.sh"; chmod 700 "$HOME/mcp-call.sh"
out=$(bash "$HOME/mcp-call.sh" loopcv tools/list 2>&1)
echo "$out" | grep -q 'create_job_search' && echo "TOOLS_OK" || { echo "TOOLS_FAIL: $out" | head -c 300; exit 1; }
sid=$(bash "$HOME/mcp-call.sh" loopcv tools/call '{"name":"create_job_search","arguments":{"title":"Senior Rust Engineer","location":"Germany","remote":true,"experience":"Senior"}}' 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); print(json.loads(d["result"]["content"][0]["text"]).get("searchId",""))' 2>/dev/null || true)
[ -n "$sid" ] && echo "CREATE_OK $sid" || { echo "CREATE_FAIL"; exit 1; }
bash "$HOME/mcp-call.sh" loopcv tools/call "{\"name\":\"get_job_results\",\"arguments\":{\"searchId\":\"$sid\",\"limit\":5}}" 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); t=json.loads(d["result"]["content"][0]["text"]); assert "jobs" in t and "total" in t; print("OK")' 2>/dev/null && echo "RESULTS_OK" || { echo "RESULTS_FAIL"; exit 1; }
REMOTE
  # Pass the base64 blobs as argv (safe: no spaces/quotes for ssh to re-parse).
  if host_exec "$host" "$remote_script" "$b64dump" "$b64client"; then ok "remote $host: tools/list + create + results all pass"
  else no "remote $host smoke failed"; fi
  rm -f "$remote_script"
}

case "$MODE" in
  verify)
    step "sops drift gate"
    if bash scripts/task/sops-drift-check.sh --all >"$TMPD/d.out" 2>&1; then ok "drift clean (all files, mirror==submodule)"; else no "drift detected"; tail -5 "$TMPD/d.out"; fi
    step "key present (non-leaking)"
    _ak=$(apikeys_file) || { _ak=""; no "apikeys plane unresolved"; }
    if [ -n "${_ak:-}" ]; then
      _k=$(secret_get '["LOOPCV"]["API"]["KEY"]' "$_ak" 2>/dev/null || true)
      if [ -n "${_k:-}" ] && [ "$_k" != "null" ]; then ok "LOOPCV.API.KEY set"; else no "LOOPCV.API.KEY missing"; fi
    else
      no "LOOPCV.API.KEY missing"
    fi
    local_smoke
    ;;
  deploy)
    [ -n "$HOST" ] || { echo "usage: loopcv-setup.sh deploy HOST" >&2; exit 2; }
    remote_smoke "$HOST"
    ;;
  *) echo "usage: loopcv-setup.sh verify | deploy HOST" >&2; exit 2 ;;
esac

echo
if [ "$fail" -eq 0 ]; then echo "LOOPCV SETUP: PASS"; else echo "LOOPCV SETUP: FAIL"; fi
exit "$fail"