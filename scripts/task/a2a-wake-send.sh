#!/usr/bin/env bash
# a2a-wake-send: wake a suspended Instabox worker, wait for its agent card, send one envelope.
# Usage: a2a-wake-send.sh <instabox-name> <base-url> <envelope-file>
# Token: bearer value in A2A_SEND_TOKEN (never argv, never printed).
# Budget: card check is one curl with --max-time 5 and curl's own --retry 5 --retry-delay 2,
# so at most 6 attempts and about 40 s; this script has no sleep and no loop.
# Env: INSTABOX_SH overrides the wake script (tests).
# Accepted is judged by parsing the reply with jq, not by substring.
# Exit: 0 sent and accepted, 2 usage, 3 wake failed, 4 agent card never answered,
#       5 POST failed or refused.
set -uo pipefail
here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

[ "$#" -eq 3 ] || { sed -n 2,3p "${BASH_SOURCE[0]}" >&2; exit 2; }
name=$1 url=${2%/} env_file=$3
case "$name" in *[!a-z0-9-]* | '') echo "a2a-wake-send: bad name" >&2; exit 2 ;; esac
case "$url" in http://* | https://*) ;; *) echo "a2a-wake-send: url must be http(s)" >&2; exit 2 ;; esac
[ -r "$env_file" ] || { echo "a2a-wake-send: cannot read $env_file" >&2; exit 2; }
[ -n "${A2A_SEND_TOKEN:-}" ] || { echo "a2a-wake-send: A2A_SEND_TOKEN not set" >&2; exit 2; }
for tool in curl jq python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "a2a-wake-send: $tool not on PATH" >&2; exit 2; }
done

wake=${INSTABOX_SH:-$here/instabox.sh}
bash "$wake" wake "$name" || { echo "a2a-wake-send: wake $name failed" >&2; exit 3; }

curl -fsS --max-time 5 --retry 5 --retry-delay 2 --retry-connrefused --retry-all-errors \
  -o /dev/null "$url/.well-known/agent-card.json" \
  || { echo "a2a-wake-send: no agent card from $url after 6 attempts" >&2; exit 4; }

hdr=$(mktemp) body=$(mktemp)
trap 'rm -f "$hdr" "$body"' EXIT
chmod 600 "$hdr"
printf 'Authorization: Bearer %s\nContent-Type: application/json\nA2A-Version: 1.0\n' \
  "$A2A_SEND_TOKEN" >"$hdr"
python3 - "$env_file" >"$body" <<'PY' || exit 5
import json, sys, uuid
text = open(sys.argv[1], encoding="utf-8").read()
print(json.dumps({"jsonrpc": "2.0", "id": str(uuid.uuid4()), "method": "SendMessage",
  "params": {"message": {"role": "user", "messageId": str(uuid.uuid4()),
  "parts": [{"text": text}]}}}))
PY
resp=$(curl -sS --max-time 30 -H "@$hdr" --data-binary "@$body" "$url/") \
  || { echo "a2a-wake-send: POST failed" >&2; exit 5; }
printf '%s\n' "$resp"
# Accepted means a JSON-RPC result whose task is not failed, rejected or canceled.
# A refusal from the worker is HTTP 200 with state TASK_STATE_FAILED, so the body decides.
jq -e 'type == "object" and (has("error") | not) and (.result != null)
  and (((.result.task.status.state // .result.status.state // "") | ascii_downcase | test("failed|rejected|cancel")) | not)' \
  >/dev/null 2>&1 <<<"$resp" || { echo "a2a-wake-send: worker did not accept the envelope" >&2; exit 5; }
