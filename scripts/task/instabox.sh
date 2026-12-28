#!/usr/bin/env bash
# InstaBox machines over the HTTP API and plain ssh — curl, jq and ssh, no
# provider CLI and nothing it installs. The key is the one sops already holds
# (`INSTABOX.API.KEY` in apikeys.yaml); `INSTABOX_API_KEY` overrides it for a
# host without the keys. Task surface: taskfiles/instabox.yml.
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
  ssh-setup <name|id>     bootstrap the Cloudflare-tunnel ssh path (clanker)
  ssh-config <name|id>    print an OpenSSH config fragment for the tunnel path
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
  local method="$1" path="$2" body="${3:-}" out code max_time
  local -a extra=()
  load_key
  max_time="${INSTABOX_API_MAX_TIME:-90}"
  case "$max_time" in
    ''|*[!0-9]*) die "INSTABOX_API_MAX_TIME must be a positive integer, not: $max_time" ;;
  esac
  [ "$max_time" -gt 0 ] || die "INSTABOX_API_MAX_TIME must be a positive integer, not: $max_time"
  [ -z "${API_IDEMPOTENCY_KEY:-}" ] || extra=(-H "Idempotency-Key: $API_IDEMPOTENCY_KEY")
  if [ -n "$body" ]; then
    out="$(curl -q -sS --max-time "$max_time" -X "$method" \
      "${extra[@]}" -H @<(printf 'X-API-Key: %s\n' "$KEY") -H 'Content-Type: application/json' \
      --data-binary "$body" -w '\n%{http_code}' "$API$path")" || die "network: $API$path unreachable"
  else
    out="$(curl -q -sS --max-time "$max_time" --retry 2 -X "$method" \
      "${extra[@]}" -H @<(printf 'X-API-Key: %s\n' "$KEY") \
      -w '\n%{http_code}' "$API$path")" || die "network: $API$path unreachable"
  fi
  code="$(printf '%s' "$out" | tail -1)"
  out="$(printf '%s' "$out" | sed '$d')"
  case "$code" in
    2*) ;;
    *)
      if jq -e '.error.code' >/dev/null 2>&1 <<<"$out" ; then
        die "$(jq -r '"api " + .error.code + ": " + (.error.message // "")' <<<"$out")"
      fi
      die "api http $code from $API$path"
      ;;
  esac
  if jq -e '.error.code' >/dev/null 2>&1 <<<"$out" ; then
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
  out="$(curl -q -sS --max-time 7200 --retry 1 -X PUT \
    -H @<(printf 'X-API-Key: %s\n' "$KEY") -H 'Content-Type: application/octet-stream' \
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
  local tmp code body
  load_key
  mkdir -p "$(dirname "$local_file")"
  tmp="$local_file.tmp.$$"
  code="$(curl -q -sS --max-time 7200 --retry 1 \
    -H @<(printf 'X-API-Key: %s\n' "$KEY") \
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
      body="$(cat "$tmp" 2>/dev/null || true)"
      rm -f "$tmp"
      file_error download "$code" "$body"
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

shq() {
  printf '%q' "$1"
}

# exec through the control plane for bootstrap only. Once the Cloudflare path is
# up, ordinary work is real ssh and does not round-trip every command as JSON.
api_exec_stdout() {
  local id="$1" command_text="$2" out code err
  out="$(api POST "/v1/machines/$id/exec" \
    "$(jq -nc --arg c "$command_text" '{cmd: $c, timeoutSeconds: 120}')")"
  code="$(jq -r '.exitCode // 0' <<<"$out")"
  if [ "$code" != 0 ]; then
    err="$(jq -r '.stderr // ""' <<<"$out" | head -c 300 | tr '\n' ' ')"
    die "bootstrap exec failed ($code): $err"
  fi
  jq -r '.stdout // ""' <<<"$out"
}

CF_ACCOUNT_ID=""
CF_TOKEN=""
load_cf() {
  local file
  [ -n "$CF_ACCOUNT_ID" ] && [ -n "$CF_TOKEN" ] && return
  file="$(apikeys_file)" || die "cannot resolve apikeys.yaml"
  CF_ACCOUNT_ID="$(secret_get '["CLOUDFLARE"]["ACCOUNT"]["ID"]' "$file")"
  CF_TOKEN="$(secret_get '["CLOUDFLARE"]["API"]["TOKEN"]' "$file")"
  [ -n "$CF_ACCOUNT_ID" ] || die "no CLOUDFLARE.ACCOUNT.ID in apikeys.yaml"
  [ -n "$CF_TOKEN" ] || die "no CLOUDFLARE.API.TOKEN in apikeys.yaml"
}

cf_api() {
  local method="$1" path="$2" body="${3:-}" out
  load_cf
  if [ -n "$body" ]; then
    out="$(curl -q -sS --max-time 45 --retry 1 -X "$method" \
      -H @<(printf 'Authorization: Bearer %s\n' "$CF_TOKEN") -H 'Content-Type: application/json' \
      --data-binary "$body" "https://api.cloudflare.com/client/v4$path")" ||
      die "network: cloudflare API unreachable"
  else
    out="$(curl -q -sS --max-time 45 --retry 1 -X "$method" \
      -H @<(printf 'Authorization: Bearer %s\n' "$CF_TOKEN") \
      "https://api.cloudflare.com/client/v4$path")" ||
      die "network: cloudflare API unreachable"
  fi
  if ! jq -e '.success == true' >/dev/null 2>&1 <<<"$out" ; then
    die "cloudflare api: $(jq -r '.errors[0].message // .error // "request failed"' <<<"$out" 2>/dev/null || printf 'request failed')"
  fi
  printf '%s' "$out"
}

cf_ssh_file() {
  printf '%s/%s.cfssh.json' "$cache" "$1"
}

cf_ssh_meta() {
  local id="$1" file
  file="$(cf_ssh_file "$id")"
  [ -s "$file" ] || die "no Cloudflare ssh bootstrap for $id; run: instabox.sh ssh-setup $id"
  CF_HOSTNAME="$(jq -r '.hostname // empty' <"$file")"
  CF_USER="$(jq -r '.user // empty' <"$file")"
  CF_KEY="$(jq -r '.identityFile // empty' <"$file")"
  [ -n "$CF_HOSTNAME" ] && [ -n "$CF_USER" ] || die "unreadable Cloudflare ssh bootstrap cache; rerun ssh-setup"
  [ -f "$CF_KEY" ] || die "ssh identity missing at $CF_KEY; rerun ssh-setup"
  CF_BIN="$(command -v cloudflared || true)"
  [ -n "$CF_BIN" ] || die "cloudflared is required on this host for the Cloudflare ssh path"
}

# The provider gateway is the documented first choice, but lumi's route to
# ssh.instabox.sh:2222 is a hard TCP timeout. Clanker already runs a remotely
# managed cloudflared tunnel for its console API; this bootstrap adds one SSH
# ingress rule to that existing tunnel, proves the connector is the same machine
# by comparing Cloudflare's connector origin_ip with the machine's Cloudflare-
# seen egress address, and installs a cache-local ed25519 key through the API.
# No private key or tunnel token enters the repo; sshd stays pubkey-only.
cf_ssh_setup() {
  local id="$1" machine name guest zone host tunnel_name service
  local key pub keypart qpub qkeypart remote_ip tunnels tunnel_id conns cur body zones zone_id records target cfbin fingerprint
  machine="$(api GET "/v1/machines/$id")"
  name="$(jq -r '.name // empty' <<<"$machine")"
  guest="$(jq -r '.guestUser // "user"' <<<"$machine")"
  [ -n "$name" ] || die "machine record has no name"
  case "$name" in
    *[!A-Za-z0-9-]*) die "machine name cannot form a DNS hostname: $name" ;;
  esac

  zone="${INSTABOX_CF_ZONE:-bountystash.com}"
  host="${INSTABOX_CF_SSH_HOST:-${name}-ssh.$zone}"
  tunnel_name="${INSTABOX_CF_TUNNEL_NAME:-bountystash-console}"
  service="${INSTABOX_CF_SSH_SERVICE:-ssh://127.0.0.1:22}"
  if [ "$name" != clanker ] && [ -z "${INSTABOX_CF_TUNNEL_NAME:-}" ]; then
    die "Cloudflare ssh bootstrap is proven only for clanker; set INSTABOX_CF_TUNNEL_NAME, INSTABOX_CF_SSH_HOST and INSTABOX_CF_ZONE deliberately"
  fi
  cfbin="$(command -v cloudflared || true)"
  [ -n "$cfbin" ] || die "cloudflared is required on this host"
  load_cf

  mkdir -p "$cache"
  chmod 700 "$cache"
  key="$cache/$id.cfssh.ed25519"
  if [ ! -f "$key" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "instabox-${name}-cfssh" -f "$key" ||
      die "could not generate $key"
  fi
  chmod 600 "$key" "$key.pub" 2>/dev/null || true
  pub="$(awk '{print $1 " " $2 " instabox-cfssh"}' "$key.pub")"
  keypart="$(awk '{print $1 " " $2}' "$key.pub")"
  qpub="$(shq "$pub")"
  qkeypart="$(shq "$keypart")"

  api_exec_stdout "$id" 'if ! sudo -n sshd -T >/dev/null 2>&1; then echo no-usable-sshd >&2; exit 3; fi
if command -v systemctl >/dev/null 2>&1 && ! systemctl is-active --quiet ssh 2>/dev/null; then
  sudo -n systemctl start ssh 2>/dev/null || sudo -n systemctl start sshd 2>/dev/null || true
fi
sudo -n sshd -T 2>/dev/null | grep -qx "pubkeyauthentication yes" || exit 4
sudo -n sshd -T 2>/dev/null | grep -qx "passwordauthentication no" || exit 5
sudo -n sshd -T 2>/dev/null | grep -qx "port 22" || exit 6
ss -lntH "sport = :22" 2>/dev/null | grep -q . || exit 7' >/dev/null

  api_exec_stdout "$id" "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && if ! grep -qF $qkeypart ~/.ssh/authorized_keys 2>/dev/null; then echo $qpub >> ~/.ssh/authorized_keys; fi && grep -qF $qkeypart ~/.ssh/authorized_keys" >/dev/null

  # clanker's tunnel token and runner already live under /data; the bootstrap
  # keeps the token owner-only and revives the connector when a stop/start did
  # not preserve processes. This is deliberately not a system service rewrite:
  # the currently running connector is left alone.
  api_exec_stdout "$id" '[ -x /data/bin/cloudflared-run ] || exit 8
[ ! -f /data/etc/cloudflared.env ] || chmod 600 /data/etc/cloudflared.env
if ! pgrep -x cloudflared >/dev/null 2>&1; then
  setsid nohup /data/bin/cloudflared-run >/tmp/clanker-cloudflared.log 2>&1 &
  sleep 2
fi
pgrep -x cloudflared >/dev/null 2>&1 || exit 9' >/dev/null

  remote_ip="$(api_exec_stdout "$id" 'curl -4fsS --max-time 15 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | sed -n "s/^ip=//p" | head -1' | tr -d '\r' | awk 'NF' | tail -1)"
  case "$remote_ip" in
    *[!0-9.]*) die "could not measure the machine's Cloudflare-seen egress address" ;;
  esac

  tunnels="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel?is_deleted=false")"
  tunnel_id="$(jq -r --arg n "$tunnel_name" '[.result[]? | select(.name == $n) | .id][0] // empty' <<<"$tunnels")"
  [ -n "$tunnel_id" ] || die "no Cloudflare tunnel named $tunnel_name"
  conns="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$tunnel_id/connections")"
  jq -e --arg ip "$remote_ip" '[.result[]?.conns[]?.origin_ip] | index($ip) != null' >/dev/null <<<"$conns" ||
    die "tunnel $tunnel_name is not connected from this machine (origin ip mismatch)"

  cur="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$tunnel_id/configurations")"
  body="$(jq -c --arg host "$host" --arg svc "$service" '
    (.result.config // {}) as $c |
    ($c.ingress // []) as $in |
    (if any($in[]?; .hostname == $host) then
       [$in[] | if .hostname == $host then . + {service: $svc} else . end]
     else
       if ($in | length) > 0 and (($in[-1].hostname? // "") == "") then
         $in[:-1] + [{hostname: $host, service: $svc}] + [$in[-1]]
       else
         $in + [{hostname: $host, service: $svc}, {service: "http_status:404"}]
       end
     end) as $rules |
    {config: ($c + {ingress: $rules})}
  ' <<<"$cur")"
  cf_api PUT "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$tunnel_id/configurations" "$body" >/dev/null

  zones="$(cf_api GET "/zones?name=$(uri_encode "$zone")")"
  zone_id="$(jq -r '.result[0].id // empty' <<<"$zones")"
  [ -n "$zone_id" ] || die "Cloudflare zone not found: $zone"
  records="$(cf_api GET "/zones/$zone_id/dns_records?name=$(uri_encode "$host")")"
  target="$tunnel_id.cfargotunnel.com"
  if jq -e --arg target "$target" '[.result[]? | select(.type == "CNAME" and .content == $target)] | length > 0' >/dev/null <<<"$records" ; then
    :
  elif jq -e '.result | length == 0' >/dev/null <<<"$records" ; then
    cf_api POST "/zones/$zone_id/dns_records" \
      "$(jq -nc --arg name "$host" --arg content "$target" '{type:"CNAME",name:$name,content:$content,proxied:true,ttl:1}')" >/dev/null
  else
    die "DNS name $host exists but does not target $target; refusing to overwrite it"
  fi

  # Pin the guest's own host key before the first connection. The key is read
  # through the authenticated InstaBox API, so the SSH path is not trust-on-first-use.
  hostkey="$(api_exec_stdout "$id" 'cat /etc/ssh/ssh_host_ed25519_key.pub' | awk '/^ssh-ed25519 /{print; exit}')"
  [ -n "$hostkey" ] || die "no ed25519 host key on the machine"
  kh="$cache/known_hosts_cf"
  touch "$kh"
  chmod 600 "$kh"
  ssh-keygen -R "$host" -f "$kh" >/dev/null 2>&1 || true
  printf '%s %s\n' "$host" "$hostkey" >>"$kh"

  jq -nc --arg host "$host" --arg user "$guest" --arg key "$key" --arg tunnel "$tunnel_id" \
    '{transport:"cloudflare-ssh",hostname:$host,user:$user,identityFile:$key,tunnelId:$tunnel,updatedAt:(now|todateiso8601)}' \
    >"$(cf_ssh_file "$id")"
  chmod 600 "$(cf_ssh_file "$id")"
  fingerprint="$(ssh-keygen -lf "$key.pub" 2>/dev/null | awk '{print $2}')"
  printf 'ssh-setup: ready: %s@%s through %s (local key fingerprint %s)\n' "$guest" "$host" "$tunnel_name" "$fingerprint"
}

cf_ssh_config() {
  local id="$1"
  cf_ssh_meta "$id"
  cat <<EOF
Host instabox-$id
  HostName $CF_HOSTNAME
  User $CF_USER
  IdentityFile $CF_KEY
  IdentitiesOnly yes
  ProxyCommand $CF_BIN access ssh --hostname %h
  StrictHostKeyChecking yes
  UserKnownHostsFile $cache/known_hosts_cf
  ServerAliveInterval 30
EOF
}

use_cf_ssh() {
  local id="$1" transport="${INSTABOX_SSH_TRANSPORT:-auto}"
  case "$transport" in
    cf | cloudflare) return 0 ;;
    gateway) return 1 ;;
    auto) [ -s "$(cf_ssh_file "$id")" ] && command -v cloudflared >/dev/null 2>&1 ;;
    *) die "INSTABOX_SSH_TRANSPORT must be auto, gateway or cloudflare" ;;
  esac
}

ssh_cf_on() {
  local id="$1"
  shift
  cf_ssh_meta "$id"
  exec ssh \
    -o "ProxyCommand=$CF_BIN access ssh --hostname %h" \
    -o StrictHostKeyChecking=yes \
    -o "UserKnownHostsFile=$cache/known_hosts_cf" \
    -o IdentitiesOnly=yes \
    -i "$CF_KEY" \
    -o ConnectTimeout=25 \
    -o ServerAliveInterval=30 \
    "$CF_USER@$CF_HOSTNAME" "$@"
}

# The gateway terminates ssh, so its host key is what a first connection asks
# about; `accept-new` pins it once into a cache known_hosts instead of a prompt
# that would hang an unattended run.
ssh_gateway_on() {
  local id="$1"
  shift
  local line token_json user host port expected scan scan_file fp cfg
  line="$(ssh_line "$id")"
  split_line "$line"
  token_json="$cache/$id.ssh.json"
  user="${HOSTARG%@*}"
  host="${HOSTARG#*@}"
  port="$PORT"
  expected="$(jq -r '.hostKeyFingerprint // empty' "$token_json" 2>/dev/null || true)"
  [ -n "$expected" ] || die "gateway ssh token response lacks hostKeyFingerprint"
  if [ ! -s "$cache/known_hosts" ]; then
    scan="$(ssh-keyscan -T 10 -p "$port" "$host" 2>/dev/null)" || die "gateway host-key scan failed"
    [ -n "$scan" ] || die "gateway host-key scan returned no key"
    scan_file="$(mktemp "$cache/.scan.XXXXXX")"
    printf '%s
' "$scan" >"$scan_file"
    fp="$(ssh-keygen -lf "$scan_file" 2>/dev/null | awk '$2 == fp {print $2; exit}' fp="$expected")"
    if [ -z "$fp" ]; then
      rm -f "$scan_file"
      die "gateway host key does not match the API fingerprint"
    fi
    mv "$scan_file" "$cache/known_hosts"
    chmod 600 "$cache/known_hosts"
  fi
  cfg="$cache/$id.gateway.sshconfig"
  cat >"$cfg" <<EOF
Host instabox-gateway-$id
  HostName $host
  User $user
  Port $port
  StrictHostKeyChecking yes
  UserKnownHostsFile $cache/known_hosts
  ConnectTimeout 25
  ServerAliveInterval 30
EOF
  chmod 600 "$cfg"
  exec ssh -F "$cfg" "instabox-gateway-$id" "$@"
}

ssh_on() {
  local id="$1"
  if use_cf_ssh "$id"; then
    shift
    ssh_cf_on "$id" "$@"
  else
    shift
    ssh_gateway_on "$id" "$@"
  fi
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
  ssh-setup)
    id="$(resolve "${1:-}")"
    cf_ssh_setup "$id"
    ;;
  ssh-config)
    id="$(resolve "${1:-}")"
    cf_ssh_config "$id"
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
    if use_cf_ssh "$id"; then
      cf_ssh_meta "$id"
      exec ssh -N \
        -L "127.0.0.1:$local_port:127.0.0.1:$remote_port" \
        -o ExitOnForwardFailure=yes \
        -o "ProxyCommand=$CF_BIN access ssh --hostname %h" \
        -o StrictHostKeyChecking=yes \
        -o "UserKnownHostsFile=$cache/known_hosts_cf" \
        -o IdentitiesOnly=yes \
        -i "$CF_KEY" \
        -o ConnectTimeout=25 \
        -o ServerAliveInterval=30 \
        "$CF_USER@$CF_HOSTNAME"
    fi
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
    timeout_seconds="${INSTABOX_EXEC_TIMEOUT:-600}"
    case "$timeout_seconds" in
      ''|*[!0-9]*) die "INSTABOX_EXEC_TIMEOUT must be a positive integer, not: $timeout_seconds" ;;
    esac
    [ "$timeout_seconds" -gt 0 ] || die "INSTABOX_EXEC_TIMEOUT must be a positive integer, not: $timeout_seconds"
    body="$(jq -nc --arg c "$*" --arg t "$timeout_seconds" \
      '{cmd: $c, timeoutSeconds: ($t | tonumber)}')"
    out="$(INSTABOX_API_MAX_TIME=$((timeout_seconds + 30)) api POST "/v1/machines/$id/exec" "$body")"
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
    # `suspend` is operator-only (task instabox:suspend runs the same gate). `wake`
    # stays open here on purpose: the unattended delphi agent cascade wakes the
    # clanker box with it, and a cloud box is not a house power action.
    if [ "$cmd" = suspend ]; then
      # shellcheck source=lib/agent-gate.sh
      . "$here/lib/agent-gate.sh"
      agent_gate instabox:suspend "task instabox:suspend"
    fi
    id="$(resolve "${1:-}")"
    API_IDEMPOTENCY_KEY="$(cat /proc/sys/kernel/random/uuid)"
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
