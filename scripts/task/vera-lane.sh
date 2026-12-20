#!/usr/bin/env bash
# vera-lane.sh — browser and credential work on vera, reached through lumi.
#
# The fleet reads job boards and fills application forms on vera (4 vCPU,
# 8 GiB, agent-browser 0.43.0 and firecrawl-local on loopback :3002) because
# Chrome does not fit on lumi's 961 MiB or delphi's 2 OCPU. Vera is on the
# tailnet now (tailscaled active+enabled, 100.114.16.46 — measured 2026-12-10:
# `ssh dev@100.114.16.46` answers vera-elven-goddess over a direct path), so
# reachability is no longer what binds the lane to lumi. The credential plane
# is: `vault` and `auth` read rbw there and hand the value to vera over the
# encrypted hop, never argv, and the lt.internal target only resolves where
# LiveTerminal's generated OpenSSH config exists.
#
# Subcommands:
#   probe                 tools, versions, services and disk on vera, as TOON
#   browser [args...]     one agent-browser command in the lane's own profile
#   page URL...           postings on a JS-rendered page, read by that browser
#   scrape URL            one page as markdown through vera's firecrawl-local
#   jd ID URL             the posting text into $APPFLOW_CONFIG/jd/<id>.txt
#   vault ITEM [FIELD]    one allowlisted rbw field, read on lumi
#   auth NAME URL ITEM    save a browser login profile from that vault item
#   mcp sync|show          the fleet's MCP dump on vera, written from sops
#
# Exit 2 = usage, 3 = a stub page (not an ad), 4 = vault locked or refused,
# 5 = a missing secret or dump, 1 = a write that failed its own check.
set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
. "${BASH_SOURCE[0]%/*}/lib/paths.sh"
jump=${VERA_JUMP:-devji@100.110.93.14}
target=${VERA_TARGET:-vera-elven-goddess.lt.internal}
profile_root=${VERA_PROFILE_ROOT:-/home/dev/.cache/vera-lane}
timeout_s=${VERA_TIMEOUT:-240}
stub_lines=${VERA_JD_MIN_LINES:-40}
allow=${RBW_ALLOW:-appflow/*}

usage() {
  cat >&2 <<'EOF'
usage: vera-lane.sh <command> [args]

  probe                 tools, versions, services and disk on vera (TOON)
  browser [args...]     run one agent-browser command on vera
  page URL...           list postings on a JS-rendered page (browser backend)
  scrape URL            one page as markdown via firecrawl-local on vera
  jd ID URL             the ad text into $APPFLOW_CONFIG/jd/<id>.txt
  vault ITEM [FIELD]    one rbw field (allowlist ${RBW_ALLOW:-appflow/*})
  auth NAME URL ITEM    save an agent-browser login profile from that item
  mcp sync|show         write or read the fleet MCP dump on vera
EOF
  exit 2
}

q() {
  printf "'%s'" "${1//\'/\'\\\'\'}"
}

# The jump is lumi by default; when this host IS lumi the hop is a loopback
# that fails on keys and host keys (measured: `task vera:tools` on lumi dies
# with host key verification before reaching vera). Compare the jump target
# against this machine's own tailscale address and skip the hop entirely.
jump_host=${jump#*@}
jump_is_self=0
if [ -n "$jump_host" ] && [ "$(tailscale ip -4 2>/dev/null | head -n 1)" = "$jump_host" ]; then
  jump_is_self=1
fi

ssh_lumi() {
  if [ "$jump_is_self" = 1 ]; then
    # ssh joins argv with spaces into one command string; reproduce that here.
    bash -c "$*"
  else
    ssh -o BatchMode=yes -o ConnectTimeout=15 "$jump" "$@"
  fi
}

# Every remote program is handed stdin as a bash script and its arguments
# positionally, so no command string is parsed twice.
run_script() {
  local args="" arg
  for arg in "$@"; do
    args+=" $(q "$arg")"
  done
  ssh_lumi "ssh -o BatchMode=yes -o ConnectTimeout=20 $(q "$target") bash -s --$args"
}

# Each session gets its own profile dir: the LiveTerminal desktop Chrome holds
# the default one, and two agent-browser sessions on one profile abort with
# ProcessSingleton. The lock is a symlink naming its holder's pid, so a dead
# holder is removable and a live one is not touched.
lock_cleanup() {
  cat <<'REMOTE'
AGENT_BROWSER_PROFILE="$VERA_PROFILE_ROOT/$AGENT_BROWSER_SESSION"
export AGENT_BROWSER_PROFILE
mkdir -p "$AGENT_BROWSER_PROFILE"
if [ -L "$AGENT_BROWSER_PROFILE/SingletonLock" ]; then
  holder=$(readlink "$AGENT_BROWSER_PROFILE/SingletonLock" 2>/dev/null || true)
  pid=${holder##*-}
  if [ -z "$pid" ] || [ ! -d "/proc/$pid" ]; then
    rm -f "$AGENT_BROWSER_PROFILE/SingletonLock"
  fi
fi
REMOTE
}

# A board's nav renders as a hundred short lines too; an ad carries section
# headings and at least one paragraph. Both are what the gate below reads.
ad_ok() {
  local file=$1 lines sections prose
  lines=$(awk 'NF' "$file" | wc -l | tr -d ' ')
  [ "$lines" -ge "$stub_lines" ] || return 1
  sections=$(grep -ciE 'aufgaben|profil|qualifikation|anforderungen|erfahrung|vorteile|benefits|requirements|qualifications|responsibilities|about the role|what you' "$file")
  prose=$(awk 'length > 300' "$file" | wc -l | tr -d ' ')
  [ "$sections" -ge 2 ] || [ "$prose" -ge 1 ]
}

broker_post() {
  local url=$1 jqprog=$2 broker
  for broker in ${FETCH_BROKER:-http://127.0.0.1:8107 https://delphi.cloudforest-kardashev.ts.net:8469}; do
    if curl -s -m 90 -X POST "$broker/v1/fetch" -H 'content-type: application/json' \
      -d "$(jq -cn --arg u "$url" "$jqprog")" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

vault_open() {
  local item=$1
  case "$item" in
    $allow) ;;
    *)
      printf 'vera-lane: %s is outside RBW_ALLOW=%s\n' "$item" "$allow" >&2
      exit 4
      ;;
  esac
  if ! ssh_lumi 'rbw unlocked' >/dev/null 2>&1; then
    printf 'vera-lane: rbw on lumi is locked; run `rbw unlock` in a lumi terminal and retry\n' >&2
    exit 4
  fi
}

cmd=${1:-}
[ "$#" -gt 0 ] && shift

case "$cmd" in
  probe)
    run_script <<'REMOTE'
set -uo pipefail
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$HOME/.nix-profile/bin:$PATH"
for b in agent-browser firecrawl-local node npm pnpm python3 cargo nix lt-screen agent-desktop docker gh; do
  path=$(command -v "$b" 2>/dev/null || true)
  printf '%s\t%s\n' "$b" "${path:--}"
done
body=$(jq -cn '{url: "https://example.com", formats: ["markdown"]}')
printf 'agent-browser-version\t%s\n' "$(agent-browser --version 2>/dev/null | head -1)"
printf 'firecrawl-version\t%s\n' "$(firecrawl-local --version 2>/dev/null | head -1)"
printf 'firecrawl-scrape\t%s\n' "$(curl -s -o /dev/null -w '%{http_code}' -m 15 -X POST http://127.0.0.1:3002/v2/scrape -H 'content-type: application/json' -d "$body" 2>/dev/null)"
printf 'listening\t%s\n' "$(ss -ltn 2>/dev/null | awk 'NR>1{print $4}' | tr '\n' ' ')"
printf 'disk\t%s\n' "$(df -B1 --output=size,avail,pcent / | tail -1 | tr -s ' ' ' ')"
printf 'mem-mib\t%s\n' "$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)"
REMOTE
    ;;

  browser)
    [ "$#" -gt 0 ] || usage
    {
      printf 'set -uo pipefail\nexport VERA_PROFILE_ROOT=%s\n' "$(q "$profile_root")"
      printf 'export AGENT_BROWSER_SESSION="%s"\n' "${AGENT_BROWSER_SESSION:-vera-lane}"
      printf 'export AGENT_BROWSER_ARGS="%s"\n' "${AGENT_BROWSER_ARGS:---no-sandbox}"
      lock_cleanup
      printf 'timeout %s agent-browser "$@"\n' "$timeout_s"
    } | run_script "$@"
    ;;

  page)
    [ "$#" -gt 0 ] || usage
    remote_cmd="env AGENT_BROWSER_SESSION=vera-page AGENT_BROWSER_PROFILE=$profile_root/vera-page AGENT_BROWSER_ARGS=--no-sandbox bash -c 'mkdir -p \"\$AGENT_BROWSER_PROFILE\"; exec python3 - \"\$@\"' vera-page --backend browser"
    for url in "$@"; do
      remote_cmd+=" $(q "$url")"
    done
    cat "$root/scripts/task/job-page-scrape.py" |
      ssh_lumi "ssh -o BatchMode=yes -o ConnectTimeout=20 $(q "$target") $(q "$remote_cmd")"
    ;;

  scrape)
    [ "$#" -eq 1 ] || usage
    run_script "$1" <<'REMOTE'
set -uo pipefail
url=$1
body=$(jq -cn --arg u "$url" '{url: $u, formats: ["markdown"]}')
reply=$(curl -fsS -m 120 -X POST http://127.0.0.1:3002/v2/scrape \
  -H 'content-type: application/json' -d "$body") || {
  printf 'vera-lane: firecrawl-local refused %s\n' "$url" >&2
  exit 1
}
printf '%s' "$reply" | jq -r 'if .success == false then .error else (.data.markdown // .markdown // "") end'
REMOTE
    ;;

  jd)
    [ "$#" -eq 2 ] || usage
    id=$1
    url=$2
    dir=${APPFLOW_CONFIG:-$HOME/.config/appflow}/jd
    mkdir -p "$dir"
    out="$dir/$id.txt"
    tmp="$out.tmp.$$"
    source_v=""
    {
      printf 'set -uo pipefail\nexport VERA_PROFILE_ROOT=%s\n' "$(q "$profile_root")"
      printf 'export AGENT_BROWSER_SESSION="%s"\n' "${AGENT_BROWSER_SESSION:-vera-jd}"
      printf 'export AGENT_BROWSER_ARGS="%s"\n' "${AGENT_BROWSER_ARGS:---no-sandbox}"
      lock_cleanup
      printf 'timeout %s agent-browser open %s >/dev/null 2>&1 || true\n' "$timeout_s" "$(q "$url")"
      printf 'timeout 60 agent-browser wait 5000 >/dev/null 2>&1 || true\n'
      printf 'timeout %s agent-browser get text body\n' "$timeout_s"
    } | run_script >"$tmp"
    source_v=vera-browser
    if grep -qiE 'almost ready|enable javascript|just a moment|checking your browser|net::err_|this site can.t be reached' "$tmp" ||
       [ "$(awk 'NF' "$tmp" | wc -l | tr -d ' ')" -lt "$stub_lines" ]; then
      # A board that walls a datacenter IP is read through the residential
      # render door instead; an ad is what both attempts are for.
      rm -f "$tmp"
      body=$(mktemp)
      broker_post "$url" '{"url":$u,"lane":"local","want":"render"}' |
        jq -r '.body // empty' >"$body" 2>/dev/null || true
      if [ -s "$body" ] && ad_ok "$body"; then
        mv "$body" "$tmp"
        source_v=broker-local-render
      else
        rm -f "$body"
        printf 'vera-lane: %s gave no ad from vera or the residential render door\n' "$url" >&2
        exit 3
      fi
    fi
    if ! ad_ok "$tmp"; then
      lines=$(awk 'NF' "$tmp" | wc -l | tr -d ' ')
      rm -f "$tmp"
      printf 'vera-lane: %s gave %s non-empty lines but no ad sections — a listing shell or a stub\n' "$url" "$lines" >&2
      exit 3
    fi
    lines=$(awk 'NF' "$tmp" | wc -l | tr -d ' ')
    mv "$tmp" "$out"
    printf 'jd\t%s\nsource\t%s\nlines\t%s\nout\t%s\n' "$url" "$source_v" "$lines" "$out"
    ;;

  vault)
    [ "$#" -ge 1 ] || usage
    item=$1
    field=${2:-password}
    vault_open "$item"
    ssh_lumi "rbw get --field $(q "$field") $(q "$item")"
    ;;

  # One MCP client file, on vera, and no second copy anywhere: a dump per agent
  # host is three files that disagree within a month, and the design roundtrip
  # only needs one place to read. Granted 2026-12-04 for Magic Patterns.
  mcp)
    sub=${1:-show}
    case "$sub" in
      sync)
        key=$(secret_get '["magicpatterns-api-key"]') || {
          printf 'vera-lane: the secrets plane has no readable magicpatterns-api-key\n' >&2
          exit 5
        }
        [ -n "$key" ] || {
          printf 'vera-lane: magicpatterns-api-key is empty\n' >&2
          exit 5
        }
        cv=$(secret_get '[\"LOOPCV\"][\"API\"][\"KEY\"]' "$(apikeys_file)") || {
          printf 'vera-lane: the apikeys plane has no readable LOOPCV.API.KEY\n' >&2
          exit 5
        }
        [ -n "$cv" ] || {
          printf 'vera-lane: LOOPCV.API.KEY is empty\n' >&2
          exit 5
        }
        dump=$(jq -cn --arg auth "Bearer $key" --arg cv "Bearer $cv" '{
          mcpServers: {
            "magic-patterns": {
              type: "http",
              url: "https://mcp.magicpatterns.com/mcp",
              headers: {Authorization: $auth, "x-mp-agent-name": "vera"}
            },
            "loopcv": {
              type: "http",
              url: "https://api.loopcv.com/mcp",
              headers: {Authorization: $cv}
            }
          }
        }')
        # The dump lands beside the target under umask 077 and is renamed into
        # place, so a client never reads half a config and a failed shape check
        # leaves the previous one intact. The key crosses the hop inside this
        # heredoc: stdin, never argv, never a printed line.
        {
          cat <<'REMOTE'
set -uo pipefail
dir=$HOME/.config/mcp
umask 077
mkdir -p "$dir"
tmp=$(mktemp "$dir/.servers.json.XXXXXX") || exit 1
cat >"$tmp" <<'MCP_DUMP'
REMOTE
          printf '%s\n' "$dump"
          cat <<'REMOTE'
MCP_DUMP
jq -e '(.mcpServers["magic-patterns"].url // "") == "https://mcp.magicpatterns.com/mcp"
       and ((.mcpServers["magic-patterns"].headers.Authorization // "") | startswith("Bearer mp_"))
       and ((.mcpServers["loopcv"].url // "") == "https://api.loopcv.com/mcp")
       and ((.mcpServers["loopcv"].headers.Authorization // "") | startswith("Bearer lpcv_"))' "$tmp" >/dev/null || {
  rm -f "$tmp"
  printf 'vera-lane: mcp sync wrote a dump that failed its own shape check\n' >&2
  exit 1
}
chmod 600 "$tmp"
mv -f "$tmp" "$dir/servers.json"
printf 'mcp\t%s\nmode\t%s\n' "$dir/servers.json" "$(stat -c '%a' "$dir/servers.json")"
REMOTE
        } | run_script
        ;;
      show)
        run_script <<'REMOTE'
set -uo pipefail
f="$HOME/.config/mcp/servers.json"
if [ ! -f "$f" ]; then
  printf 'vera-lane: no MCP dump at %s — run: task vera:mcp:sync\n' "$f" >&2
  exit 5
fi
jq -e . "$f" >/dev/null 2>&1 || {
  printf 'vera-lane: %s is not valid JSON\n' "$f" >&2
  exit 1
}
# The bearer is reported as set or unset, never printed: this file holds the
# fleet's one copy of a live design key.
jq -r '
  .mcpServers | to_entries[] |
  ["server\t" + .key,
   "url\t" + (.value.url // .value.command // "-"),
   "agent\t" + (.value.headers["x-mp-agent-name"] // "-"),
   "auth\t" + (if ((.value.headers.Authorization // "") | startswith("Bearer ")) then "bearer-set" else "none" end)][]
' "$f"
printf 'file\t%s\nmode\t%s\n' "$f" "$(stat -c '%a' "$f")"
REMOTE
        ;;
      *)
        usage
        ;;
    esac
    ;;

  auth)
    [ "$#" -eq 3 ] || usage
    name=$1
    url=$2
    item=$3
    vault_open "$item"
    raw=$(ssh_lumi "rbw get --raw $(q "$item")") || exit 4
    user=$(printf '%s' "$raw" | jq -r '.data.username // empty')
    pass=$(printf '%s' "$raw" | jq -r '.data.password // empty')
    if [ -z "$pass" ]; then
      printf 'vera-lane: %s holds no password\n' "$item" >&2
      exit 4
    fi
    printf 'user\t%s\n' "${user:-unknown}"
    {
      printf 'set -uo pipefail\nexport VERA_PROFILE_ROOT=%s\n' "$(q "$profile_root")"
      printf 'export AGENT_BROWSER_SESSION="%s"\n' "${AGENT_BROWSER_SESSION:-vera-lane}"
      printf 'export AGENT_BROWSER_ARGS="%s"\n' "${AGENT_BROWSER_ARGS:---no-sandbox}"
      lock_cleanup
      printf 'pass=%s\n' "$(q "$pass")"
      printf 'printf %%s\\n "$pass" | timeout %s agent-browser auth save "$1" --url "$2" --username "$3" --password-stdin\n' "$timeout_s"
    } | run_script "$name" "$url" "$user"
    printf 'auth-profile\t%s\nurl\t%s\n' "$name" "$url"
    ;;

  *)
    usage
    ;;
esac
