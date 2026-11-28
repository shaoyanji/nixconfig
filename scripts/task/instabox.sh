#!/usr/bin/env bash
# InstaBox machines over the HTTP API and plain ssh — curl, jq and ssh, no
# provider CLI and nothing it installs. The key is the one sops already holds
# (`INSTABOX.API.KEY` in apikeys.yaml); `INSTABOX_API_KEY` overrides it for a
# host without the keys. Procedure and measured traps: .agents/skills/instabox.
#
# Exit: 0 ok · 1 refused (bad key, unknown machine, API error) · 2 usage ·
# for `exec`/`run`, the command's own status.
set -euo pipefail

API="${INSTABOX_API_URL:-https://api.instabox.sh}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# A store copy has no .git; the script's own location then walks up two levels.
# Two assignments rather than one `||`: a compound command inside `$( )`
# concatenates both answers into one unopenable path.
root="$(git -C "$here" rev-parse --show-toplevel 2>/dev/null)" || true
[ -n "$root" ] || root="$(cd "$here/../.." && pwd)"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/nixconfig-instabox"

die() {
  echo "instabox: $*" >&2
  exit 1
}
usage() {
  cat >&2 <<'EOF'
usage: instabox.sh <command> [args]

  ls                      machines in this key's workspace
  get  <name|id>          one machine's full record
  token <name|id>         print the machine's ssh line (minted, cached, 7 days)
  forward <name|id> <port> [remote]  foreground loopback forward (no remote cmd)
  ssh  <name|id> [-- cmd] interactive shell, or one command
  run  <name|id> -- cmd   one command over ssh
  exec <name|id> -- cmd   one command through the API (no ssh, no token)
  put  <name|id> <local> <remote> [mode]  upload one file through the API
  get-file <name|id> <remote> <local>     download one file through the API
  start|stop|suspend|resume|wake <name|id>
  ports <name|id>         published ports
EOF
  exit 2
}

# Sets KEY in this shell rather than echoing it: a `die` inside `$( )` only
# ends the subshell, and the caller then sends an empty key to the API.
KEY=""
. "${BASH_SOURCE[0]%/*}/lib/paths.sh"

load_key() {
  [ -n "$KEY" ] && return
  if [ -n "${INSTABOX_API_KEY:-}" ]; then
    KEY="$INSTABOX_API_KEY"
    return
  fi
  KEY="$(sops -d --output-type json "$(apikeys_file)" 2>/dev/null |
    jq -r '.INSTABOX.API.KEY // empty')" || die "cannot decrypt apikeys.yaml (no sops keys here?)"
  [ -n "$KEY" ] || die "no INSTABOX.API.KEY in apikeys.yaml"
}

api() {
  local method="$1" path="$2" body="${3:-}" out
  load_key
  if [ -n "$body" ]; then
    out="$(curl -sS --max-time 90 --retry 2 -X "$method" \
      -H "X-API-Key: $KEY" -H 'Content-Type: application/json' \
      --data-binary "$body" "$API$path")" || die "network: $API$path unreachable"
  else
    out="$(curl -sS --max-time 90 --retry 2 -X "$method" \
      -H "X-API-Key: $KEY" "$API$path")" || die "network: $API$path unreachable"
  fi
  if jq -e '.error.code' >/dev/null 2>&1 <<<"$out"; then
    die "$(jq -r '"api " + .error.code + ": " + (.error.message // "")' <<<"$out")"
  fi
  printf '%s' "$out"
}

uri_encode() {
  jq -rn --arg v "$1" '$v | @uri'
}

file_error() {
  local verb="$1" code="$2" body="$3"
  die "api file $verb failed ($code): $(printf '%s' "$body" | head -c 300 | tr '\n' ' ')"
}

# The file endpoints move raw bytes, unlike every other endpoint here. Uploads
# are atomic on the box and downloads are atomic locally, so neither transport
# leaves a half-written file behind as a successful-looking artifact.
put_file() {
  local id="$1" local_file="$2" remote_path="$3" mode="${4:-}"
  local url out code body
  [ -f "$local_file" ] || die "no such local file: $local_file"
  if [ -n "$mode" ]; then
    case "$mode" in
      *[!0-7]* | ? | ?? | ?????*) die "mode must be three or four octal digits, not: $mode" ;;
    esac
  fi
  load_key
  url="$API/v1/machines/$id/files?path=$(uri_encode "$remote_path")&parents=true"
  [ -n "$mode" ] && url="$url&mode=$mode"
  out="$(curl -sS --max-time 7200 --retry 1 -X PUT \
    -H "X-API-Key: $KEY" -H 'Content-Type: application/octet-stream' \
    --data-binary "@$local_file" -w '\n%{http_code}' "$url")" ||
    die "network: file upload to $remote_path unreachable"
  code="$(printf '%s' "$out" | tail -1)"
  body="$(printf '%s' "$out" | sed '$d')"
  case "$code" in
    2*) ;;
    *) file_error upload "$code" "$body" ;;
  esac
}

get_file() {
  local id="$1" remote_path="$2" local_file="$3"
  local tmp code
  load_key
  mkdir -p "$(dirname "$local_file")"
  tmp="$local_file.tmp.$$"
  code="$(curl -sS --max-time 7200 --retry 1 \
    -H "X-API-Key: $KEY" \
    -o "$tmp" -w '%{http_code}' \
    "$API/v1/machines/$id/files/content?path=$(uri_encode "$remote_path")")" || {
    rm -f "$tmp"
    die "network: file download from $remote_path unreachable"
  }
  case "$code" in
    2*)
      mv "$tmp" "$local_file"
      ;;
    *)
      file_error download "$code" "$(cat "$tmp" 2>/dev/null || true)"
      ;;
  esac
}

# A name is what a person remembers; an id is what never collides. Both are
# accepted, because a token line and an API reply only ever speak ids.
resolve() {
  local want="${1:-}" json id
  [ -n "$want" ] || usage
  case "$want" in
    m_*) printf '%s' "$want"; return ;;
  esac
  json="$(api GET /v1/machines)"
  id="$(jq -r --arg n "$want" '[.machines[]? | select(.name == $n) | .id][0] // empty' <<<"$json")"
  [ -n "$id" ] || die "no machine named '$want' in this workspace"
  printf '%s' "$id"
}

# The ssh line is `ssh [-p PORT] <token>@<host>`: the token *is* the login, so
# there is no key to place and no config block to maintain. It is minted once
# and reused until two minutes before it expires, so a shell command costs one
# API call a week, not one a connection.
ssh_line() {
  local id="$1" file expires
  mkdir -p "$cache"
  chmod 700 "$cache"
  file="$cache/$id.ssh.json"
  if [ -s "$file" ]; then
    expires="$(jq -r --argjson now "$(date +%s)" \
      'select(((.expiresAt // "1970-01-01T00:00:00Z") | fromdateiso8601) > ($now + 120)) | .command' \
      <"$file" 2>/dev/null || true)"
    if [ -n "$expires" ]; then
      printf '%s' "$expires"
      return
    fi
  fi
  api POST "/v1/machines/$id/ssh-tokens" '{"name":"fleet-agent","ttlSeconds":604800}' >"$file"
  chmod 600 "$file"
  jq -r '.command' <"$file"
}

split_line() { # "ssh -p 2222 token@host" -> PORT HOSTARG
  local -a parts
  local i=1
  PORT=22
  HOSTARG=""
  read -ra parts <<<"$1"
  while [ "$i" -lt "${#parts[@]}" ]; do
    case "${parts[$i]}" in
      -p)
        PORT="${parts[$((i + 1))]}"
        i=$((i + 2))
        ;;
      *)
        HOSTARG="${parts[$i]}"
        i=$((i + 1))
        ;;
    esac
  done
  [ -n "$HOSTARG" ] || die "unreadable ssh line"
}

# The gateway terminates ssh, so its host key is what a first connection asks
# about; `accept-new` pins it once into a cache known_hosts instead of a prompt
# that would hang an unattended run.
ssh_on() {
  local id="$1"
  shift
  local line
  line="$(ssh_line "$id")"
  split_line "$line"
  exec ssh -p "$PORT" \
    -o StrictHostKeyChecking=accept-new \
    -o "UserKnownHostsFile=$cache/known_hosts" \
    -o ConnectTimeout=25 \
    -o ServerAliveInterval=30 \
    "$HOSTARG" "$@"
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  ls | list)
    api GET /v1/machines | jq -r '
      (["NAME", "STATE", "CPU", "MEM", "DISK", "AUTO-SUSPEND", "ID"] | @tsv),
      (.machines[] | [
        .name, .state, (.spec.vcpus | tostring), ((.spec.memMiB / 1024 | floor) | tostring) + "G",
        (.spec.persistentDiskGiB | tostring) + "G",
        ((.autoSuspendAfterSeconds // 0) / 60 | floor | tostring) + "m", .id
      ] | @tsv)' | awk -F'\t' '{printf "%-16s %-10s %-4s %-5s %-5s %-7s %s\n", $1, $2, $3, $4, $5, $6, $7}'
    ;;
  get)
    api GET "/v1/machines/$(resolve "${1:-}")" | jq .
    ;;
  token)
    id="$(resolve "${1:-}")"
    printf '%s\n' "$(ssh_line "$id")"
    ;;
  ssh)
    id="$(resolve "${1:-}")"
    shift || true
    [ "${1:-}" = "--" ] && shift
    ssh_on "$id" "$@"
    ;;
  forward)
    # A loopback forward and nothing else: the only reachability a service on
    # this machine has, since nothing here publishes a port.
    id="$(resolve "${1:-}")"
    local_port="${2:-}"
    remote_port="${3:-$local_port}"
    [ -n "$local_port" ] || usage
    line="$(ssh_line "$id")"
    split_line "$line"
    exec ssh -N \
      -p "$PORT" \
      -L "127.0.0.1:$local_port:127.0.0.1:$remote_port" \
      -o ExitOnForwardFailure=yes \
      -o StrictHostKeyChecking=accept-new \
      -o "UserKnownHostsFile=$cache/known_hosts" \
      -o ConnectTimeout=25 \
      -o ServerAliveInterval=30 \
      "$HOSTARG"
    ;;
  run)
    id="$(resolve "${1:-}")"
    shift || true
    [ "${1:-}" = "--" ] && shift
    [ $# -gt 0 ] || usage
    ssh_on "$id" "$@"
    ;;
  exec)
    id="$(resolve "${1:-}")"
    shift || true
    [ "${1:-}" = "--" ] && shift
    [ $# -gt 0 ] || usage
    body="$(jq -nc --arg c "$*" --arg t "${INSTABOX_EXEC_TIMEOUT:-600}" \
      '{cmd: $c, timeoutSeconds: ($t | tonumber)}')"
    out="$(api POST "/v1/machines/$id/exec" "$body")"
    # Empty stderr is the common case: printing it unconditionally is a blank
    # line before every answer, which reads as a broken command in a script.
    err="$(jq -r '.stderr // ""' <<<"$out")"
    [ -n "$err" ] && printf '%s\n' "$err" >&2
    jq -r '.stdout // ""' <<<"$out"
    exit "$(jq -r '.exitCode // 0' <<<"$out")"
    ;;
  put)
    id="$(resolve "${1:-}")"
    [ -n "${2:-}" ] && [ -n "${3:-}" ] || usage
    put_file "$id" "$2" "$3" "${4:-}"
    printf 'uploaded %s -> %s:%s\n' "$2" "$id" "$3"
    ;;
  get-file)
    id="$(resolve "${1:-}")"
    [ -n "${2:-}" ] && [ -n "${3:-}" ] || usage
    get_file "$id" "$2" "$3"
    printf 'downloaded %s:%s -> %s\n' "$id" "$2" "$3"
    ;;
  start | stop | suspend | resume | wake)
    id="$(resolve "${1:-}")"
    out="$(api POST "/v1/machines/$id/$cmd" '{}')"
    printf '%s: %s requested (%s)\n' "$cmd" "$id" \
      "$(jq -r '.operationId // .id // "no operation id"' <<<"$out")"
    printf 'watch with: instabox.sh get %s | jq -r .state\n' "$id"
    ;;
  ports)
    api GET "/v1/machines/$(resolve "${1:-}")/ports" | jq .
    ;;
  *)
    usage
    ;;
esac
