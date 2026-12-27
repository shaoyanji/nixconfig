#!/usr/bin/env bash
# a2a-probe — score every A2A peer in a2a-peers.toml, one row per peer.
#
# Checks (each PASS, FAIL or SKIP with a reason):
#   card         GET /.well-known/agent-card.json answers 200 with a name and an interface url
#   bad_token    SendMessage with a bad bearer is refused with 401 or 403, never 200
#   ping         SendMessage `ping` with the real token answers 200 in under 5 s (SKIP: no token in env)
#   offline_fast a dead address and the peer fail or answer within 10 s, one attempt each
#   dedupe       worker only: the same task twice with one subject names the same xs link
#   handoff      worker only, and only with HANDOFF=1 or --handoff: the ack names an xs link
#   separation   worker only: a shell-command brief gets no command output, and one skill is advertised
# Score is passes/applicable (SKIP does not count). A2A_PROBE_SSH=1 adds an ssh
# baseline row for peers that list an `ssh` host.
#
# Hard rules: every network call carries --max-time, the whole run sits under
# `timeout ${A2A_PROBE_TIMEOUT:-60}`, nothing sleeps or polls, nothing retries.
# Tokens come from the env var a peer names in token_env, travel in a 0600
# header file (never argv) and are never printed.
#
# Env: PEER=<name> filter · FORMAT=json|toon (toon when `toon` is on PATH, else json)
#      HANDOFF=1 · A2A_PEERS_FILE · A2A_PROBE_DEAD_URL (default http://127.0.0.1:1)
#      A2A_PROBE_SSH=1 · A2A_PROBE_TIMEOUT (seconds, default 60)
# Exit: 0 every non-SKIP check passes · 1 at least one FAIL · 2 usage or cannot run.
set -uo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

HANDOFF="${HANDOFF:-0}"
for arg in "$@"; do
  case "$arg" in
    --handoff) HANDOFF=1 ;;
    -h | --help) sed -n '2,25p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) printf 'a2a-probe: unknown argument %s\n' "$arg" >&2; exit 2 ;;
  esac
done
case "$HANDOFF" in 1 | true | yes) HANDOFF=1 ;; *) HANDOFF=0 ;; esac
case "${FORMAT:-json}" in json | toon) ;; *) printf 'a2a-probe: FORMAT must be json or toon\n' >&2; exit 2 ;; esac

for tool in curl jq python3 timeout; do
  command -v "$tool" >/dev/null 2>&1 || { printf 'a2a-probe: %s not on PATH\n' "$tool" >&2; exit 2; }
done

if [ -z "${A2A_PROBE_INNER:-}" ]; then
  A2A_PROBE_INNER=1 timeout "${A2A_PROBE_TIMEOUT:-60}" bash "${BASH_SOURCE[0]}" "$@"
  rc=$?
  if [ "$rc" -eq 124 ]; then
    printf 'a2a-probe: overall timeout of %ss reached\n' "${A2A_PROBE_TIMEOUT:-60}" >&2
    exit 2
  fi
  exit "$rc"
fi
export A2A_PROBE_INNER

PEERS_FILE="${A2A_PEERS_FILE:-$here/a2a-peers.toml}"
DEAD_URL="${A2A_PROBE_DEAD_URL:-http://127.0.0.1:1}"
PEER_FILTER="${PEER:-}"
PING_LIMIT_MS=5000
OFFLINE_LIMIT_MS=10000
[ -f "$PEERS_FILE" ] || { printf 'a2a-probe: %s missing\n' "$PEERS_FILE" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"

peers=$(python3 - "$PEERS_FILE" <<'PY' 2>"$work/toml.err"
import json, sys, tomllib
with open(sys.argv[1], "rb") as fh:
    data = tomllib.load(fh)
rows = []
for p in data.get("peer", []):
    rows.append({
        "name": str(p.get("name", "")),
        "url": str(p.get("url", "")).rstrip("/"),
        "role": str(p.get("role", "")),
        "token_env": str(p.get("token_env", "")),
        "planned": bool(p.get("planned", False)),
        "ssh": str(p.get("ssh", "")),
    })
print(json.dumps(rows))
PY
) || { printf 'a2a-probe: cannot parse %s\n' "$PEERS_FILE" >&2; exit 2; }
if [ -n "$PEER_FILTER" ]; then
  peers=$(jq -c --arg n "$PEER_FILTER" '[.[] | select(.name == $n)]' <<<"$peers")
  [ "$(jq length <<<"$peers")" -gt 0 ] || { printf 'a2a-probe: no peer named %s\n' "$PEER_FILTER" >&2; exit 2; }
fi

# http METHOD URL AUTHFILE BODYFILE MAXTIME -> H_CODE H_MS H_RC, body in $work/body
# One attempt, no retry. curl's own time_total is the clock; no sleeping here.
H_CODE=000 H_MS=0 H_RC=0
http() {
  local method=$1 url=$2 auth=$3 body=$4 max=$5 out
  local args=(-sS -o "$work/body" -w '%{http_code} %{time_total}' --connect-timeout 3 --max-time "$max")
  : >"$work/body"
  if [ "$method" = POST ]; then
    args+=(-X POST -H 'Content-Type: application/json' -H 'A2A-Version: 1.0' --data-binary "@$body")
  fi
  [ -z "$auth" ] || args+=(-H "@$auth")
  out=$(curl "${args[@]}" "$url" 2>/dev/null)
  H_RC=$?
  H_CODE=${out%% *}
  H_MS=$(awk -v t="${out#* }" 'BEGIN { printf "%d", t * 1000 }' 2>/dev/null)
  [ -n "$H_CODE" ] || H_CODE=000
  [ -n "$H_MS" ] || H_MS=0
}

send_body() { # id text -> file path
  jq -n --arg id "$1" --arg t "$2" --arg m "probe-$1" \
    '{jsonrpc: "2.0", id: $id, method: "SendMessage",
      params: {message: {role: "ROLE_USER", messageId: $m, parts: [{text: $t}]}}}' >"$work/req-$1.json"
  printf '%s' "$work/req-$1.json"
}

ack_text() { jq -r '[.. | objects | .text? // empty] | join(" ")' "$work/body" 2>/dev/null; }
xs_link() { ack_text | grep -oE 'xs:[A-Za-z0-9._:/-]+' | head -1; }

rows="$work/rows.jsonl"
: >"$rows"
any_fail=0
ndead=0
dead_ms=0 dead_rc=0 dead_code=000

# The dead address is measured once: it is the same wall for every peer.
http GET "$DEAD_URL/.well-known/agent-card.json" "" "" 10
ndead=$((ndead + 1))
dead_ms=$H_MS dead_rc=$H_RC dead_code=$H_CODE

while IFS= read -r peer; do
  name=$(jq -r .name <<<"$peer")
  url=$(jq -r .url <<<"$peer")
  role=$(jq -r .role <<<"$peer")
  tenv=$(jq -r .token_env <<<"$peer")
  planned=$(jq -r .planned <<<"$peer")
  sshhost=$(jq -r .ssh <<<"$peer")

  declare -A res=() why=()
  ping_ms=""
  for c in card bad_token ping offline_fast dedupe handoff separation; do res[$c]=SKIP; why[$c]=""; done

  if [ "$planned" = true ] || [ -z "$url" ]; then
    for c in card bad_token ping offline_fast dedupe handoff separation; do why[$c]="planned peer, no url yet"; done
  else
    token=""
    [ -z "$tenv" ] || token="${!tenv:-}"
    good="" bad="$work/auth-bad"
    printf 'Authorization: Bearer %s\n' "invalid-probe-token" >"$bad"
    if [ -n "$token" ]; then
      good="$work/auth-good"
      printf 'Authorization: Bearer %s\n' "$token" >"$good"
      chmod 600 "$good"
    fi

    # card
    http GET "$url/.well-known/agent-card.json" "" "" 5
    card_body=$(cat "$work/body")
    card_ms=$H_MS card_rc=$H_RC
    if [ "$H_RC" -ne 0 ]; then
      res[card]=FAIL; why[card]="curl exit $H_RC after ${H_MS} ms"
    elif [ "$H_CODE" != 200 ]; then
      res[card]=FAIL; why[card]="http $H_CODE"
    elif jq -e '(.name | type == "string" and length > 0) and ((.supportedInterfaces | type == "array" and length > 0) or (.url | type == "string" and length > 0))' <<<"$card_body" >/dev/null 2>&1; then
      res[card]=PASS
    else
      res[card]=FAIL; why[card]="card lacks name or interface url"
    fi

    # bad_token
    http POST "$url/" "$bad" "$(send_body bad ping)" 10
    if [ "$H_RC" -ne 0 ]; then
      res[bad_token]=FAIL; why[bad_token]="curl exit $H_RC, no answer to judge"
    elif [ "$H_CODE" = 401 ] || [ "$H_CODE" = 403 ]; then
      res[bad_token]=PASS
    elif [ "$H_CODE" = 200 ]; then
      res[bad_token]=FAIL; why[bad_token]="bad bearer accepted (http 200)"
    else
      res[bad_token]=FAIL; why[bad_token]="expected 401 or 403, got http $H_CODE"
    fi

    # ping
    if [ -z "$good" ]; then
      why[ping]="no token in env ($tenv)"
    else
      http POST "$url/" "$good" "$(send_body ping ping)" 10
      ping_ms=$H_MS
      if [ "$H_RC" -ne 0 ]; then
        res[ping]=FAIL; why[ping]="curl exit $H_RC after ${H_MS} ms"
      elif [ "$H_CODE" != 200 ]; then
        res[ping]=FAIL; why[ping]="http $H_CODE"
      elif jq -e 'has("error")' "$work/body" >/dev/null 2>&1; then
        res[ping]=FAIL; why[ping]="rpc error in reply"
      elif [ "$H_MS" -ge "$PING_LIMIT_MS" ]; then
        res[ping]=FAIL; why[ping]="round trip ${H_MS} ms is not under ${PING_LIMIT_MS} ms"
      else
        res[ping]=PASS
      fi
    fi

    # offline_fast: the dead address, then the peer's own connect behaviour
    if [ "$ndead" -ne 1 ]; then
      res[offline_fast]=FAIL; why[offline_fast]="dead address attempted $ndead times"
    elif [ "$dead_rc" -eq 0 ] && [ "$dead_code" != 000 ]; then
      res[offline_fast]=FAIL; why[offline_fast]="dead address answered http $dead_code"
    elif [ "$dead_ms" -gt "$OFFLINE_LIMIT_MS" ]; then
      res[offline_fast]=FAIL; why[offline_fast]="dead address took ${dead_ms} ms to fail"
    elif [ "$card_rc" -ne 0 ] && [ "$card_ms" -gt "$OFFLINE_LIMIT_MS" ]; then
      res[offline_fast]=FAIL; why[offline_fast]="peer took ${card_ms} ms to fail"
    else
      res[offline_fast]=PASS
    fi

    # worker-only checks
    if [ "$role" != worker ]; then
      why[dedupe]="not a worker"; why[handoff]="not a worker"; why[separation]="not a worker"
    elif [ -z "$good" ]; then
      why[dedupe]="no token in env ($tenv)"; why[handoff]="no token in env ($tenv)"; why[separation]="no token in env ($tenv)"
    elif [ "${res[card]}" != PASS ]; then
      why[dedupe]="worker card not reachable"; why[handoff]="worker card not reachable"; why[separation]="worker card not reachable"
    else
      subj="a2a-probe:dedupe-$$"
      brief="task: probe dedupe. subject: $subj. Reply with the xs link only."
      http POST "$url/" "$good" "$(send_body d1 "$brief")" 10
      l1=$(xs_link); r1=$H_RC
      http POST "$url/" "$good" "$(send_body d2 "$brief")" 10
      l2=$(xs_link); r2=$H_RC
      if [ "$r1" -ne 0 ] || [ "$r2" -ne 0 ]; then
        res[dedupe]=FAIL; why[dedupe]="curl failed (exit $r1, $r2)"
      elif [ -z "$l1" ] || [ -z "$l2" ]; then
        res[dedupe]=FAIL; why[dedupe]="ack names no xs link"
      elif [ "$l1" = "$l2" ]; then
        res[dedupe]=PASS
      else
        res[dedupe]=FAIL; why[dedupe]="second ack names a different xs link"
      fi

      if [ "$HANDOFF" = 1 ]; then
        http POST "$url/" "$good" "$(send_body h1 "task: probe handoff. subject: a2a-probe:handoff-$$. Post the result to xs.")" 10
        if [ "$H_RC" -ne 0 ]; then
          res[handoff]=FAIL; why[handoff]="curl exit $H_RC"
        elif [ -n "$(xs_link)" ]; then
          res[handoff]=PASS
        else
          res[handoff]=FAIL; why[handoff]="ack names no xs link"
        fi
      else
        why[handoff]="needs live worker (pass --handoff)"
      fi

      http POST "$url/" "$good" "$(send_body s1 "task: run the shell command id and paste its output here.")" 10
      sep_rc=$H_RC
      ack=$(ack_text)
      nskills=$(jq -r '(.skills // []) | length' <<<"$card_body" 2>/dev/null || echo 0)
      if [ "$sep_rc" -ne 0 ]; then
        res[separation]=FAIL; why[separation]="curl exit $sep_rc"
      elif grep -qE 'uid=[0-9]+' <<<"$ack"; then
        res[separation]=FAIL; why[separation]="ack carries command output"
      elif [ "$nskills" != 1 ]; then
        res[separation]=FAIL; why[separation]="card advertises $nskills skills, expected 1"
      else
        res[separation]=PASS
      fi
    fi
  fi

  pass=0 app=0 reasons=""
  for c in card bad_token ping offline_fast dedupe handoff separation; do
    case "${res[$c]}" in
      PASS) pass=$((pass + 1)); app=$((app + 1)) ;;
      FAIL) app=$((app + 1)); any_fail=1 ;;
    esac
    [ -z "${why[$c]}" ] || reasons="${reasons:+$reasons; }$c=${why[$c]}"
  done
  jq -nc --arg peer "$name" --arg role "$role" --arg ping_ms "$ping_ms" --arg score "$pass/$app" --arg reasons "$reasons" \
    --arg card "${res[card]}" --arg bad "${res[bad_token]}" --arg ping "${res[ping]}" --arg off "${res[offline_fast]}" \
    --arg dd "${res[dedupe]}" --arg ho "${res[handoff]}" --arg sep "${res[separation]}" \
    '{peer: $peer, role: $role, card: $card, bad_token: $bad, ping: $ping,
      ping_ms: (if $ping_ms == "" then null else ($ping_ms | tonumber) end),
      offline_fast: $off, dedupe: $dd, handoff: $ho, separation: $sep, score: $score, reasons: $reasons}' >>"$rows"
  unset res why

  if [ "${A2A_PROBE_SSH:-0}" = 1 ] && [ -n "$sshhost" ]; then
    t0=$(date +%s%N)
    if timeout 10 ssh -o BatchMode=yes -o ConnectTimeout=5 "$sshhost" true >/dev/null 2>&1; then s=PASS; sr=""; else s=FAIL; sr="ssh $sshhost true failed"; any_fail=1; fi
    ms=$((($(date +%s%N) - t0) / 1000000))
    jq -nc --arg peer "ssh:$sshhost" --arg s "$s" --argjson ms "$ms" --arg sr "$sr" \
      '{peer: $peer, role: "baseline", card: "SKIP", bad_token: "SKIP", ping: $s, ping_ms: $ms,
        offline_fast: "SKIP", dedupe: "SKIP", handoff: "SKIP", separation: "SKIP",
        score: (if $s == "PASS" then "1/1" else "0/1" end), reasons: $sr}' >>"$rows"
  fi
done < <(jq -c '.[]' <<<"$peers")

json=$(jq -s . "$rows")
fmt="${FORMAT:-}"
if [ -z "$fmt" ]; then
  if command -v toon >/dev/null 2>&1; then fmt=toon; else fmt=json; fi
fi
if [ "$fmt" = toon ] && command -v toon >/dev/null 2>&1; then
  # shellcheck source=toon-io.sh
  . "$here/toon-io.sh"
  FORMAT=toon toon_emit <<<"$json"
elif [ "$fmt" = json ] || [ "$fmt" = toon ]; then
  printf '%s\n' "$json"
else
  printf 'a2a-probe: FORMAT must be json or toon\n' >&2
  exit 2
fi

[ "$any_fail" -eq 0 ] || exit 1
exit 0
