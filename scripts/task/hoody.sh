#!/usr/bin/env bash
# hoody.sh — drive the Hoody cloud computer from ANY fleet host.
#
# A Hoody computer accepts exactly ONE ssh_public_key, so there is no key-per-host
# story: one holder host keeps the key and terminates the connection, and every
# other host sends its command through that holder. ProxyJump and -W cannot
# substitute — they forward raw TCP, so the final handshake is still signed by the
# caller's own key and the reverse proxy refuses it.
#
# HOODY_HOLDER defaults to delphi. On the holder the ssh runs locally; elsewhere it
# is relayed with the command base64-encoded, which avoids re-quoting every hop.
#
# Repairs are two, and neither is a code change:
#   * the registered key changes -> cron df546d86da30 swaps it 2027-01-01; re-run
#     `hoody:key` to read the fingerprint the proxy will accept
#   * the computer is rebuilt   -> its id changes; update HOODY_COMPUTER and the
#     inventory entry together
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/paths.sh"

REPO="${NIXCONFIG_REPO:-$HOME/Documents/nixconfig}"
HOLDER="${HOODY_HOLDER:-delphi}"
COMPUTER="${HOODY_COMPUTER:-68370c76e84588bc1dffac8c}"
API="${HOODY_API:-https://api.hoody.com/api/v1}"
KEY="${HOODY_KEY:-$HOME/.ssh/id_ed25519}"
SSH_OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o PreferredAuthentications=publickey
          -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15)

usage() {
  cat <<'USAGE'
usage: hoody.sh <command> [args]

status               computer record from the API: state, image, disk, SSH key fingerprint, ssh_hostname
key                  the fingerprint of the SSH key the proxy will accept
ssh-host             print the ssh_hostname the proxy answers on
ssh [cmd...]         open a shell on the computer, or run one command:
                     task hoody:ssh -- 'uname -a'
sops-token           prove HOODY_TOKEN decrypts on the holder, without printing it
USAGE
}

is_holder() { [ "$(hostname -s)" = "$HOLDER" ] || [ "$(hostname)" = "$HOLDER" ]; }

# Run a shell string on the holder (locally when this IS the holder).
on_holder() {
  local script="$1"
  if is_holder; then
    bash -c "$script"
  else
    ssh -o BatchMode=yes -o ConnectTimeout=15 "$HOLDER" "$script"
  fi
}

# Run a shell string ON THE COMPUTER, through the holder.
on_computer() {
  local cmd="$1" b64
  b64=$(printf '%s' "$cmd" | base64 -w0)
  local inner="echo $b64 | base64 -d | bash"
  local outer="ssh ${SSH_OPTS[*]} root@\$H $inner"
  on_holder "H=\$(bash $REPO/scripts/task/hoody.sh ssh-host) && $outer"
}

computer_json() {
  local script
  script=$(cat <<EOF
T=\$(cd $REPO && . scripts/task/lib/paths.sh && sops -d --extract '["ai-services-shared-env"]' "\$(secret_file)" | sed -n 's/^HOODY_TOKEN=//p')
[ -n "\$T" ] || { echo "hoody: HOODY_TOKEN did not decrypt" >&2; exit 1; }
curl -fsS --max-time 25 -H "Authorization: Bearer \$T" "$API/computers/$COMPUTER"
EOF
)
  on_holder "$script"
}

case "${1:-}" in
  status)
    computer_json | python3 -c '
import json,sys
d=json.load(sys.stdin)["data"]
print("computer   %s  name=%s  status=%s" % (d.get("id"), d.get("name"), d.get("status")))
print("server     %s / %s  image=%s" % (d.get("server_name"), d.get("subserver_name"), d.get("computer_image")))
print("ssh host   %s" % d.get("ssh_hostname"))
print("ssh key    %s  installed=%s" % (d.get("ssh_key_fingerprint"), d.get("ssh_key_installed_at")))
print("key line   %s" % (d.get("ssh_public_key") or "")[:78])
es = d.get("env_sync") or {}
print("env sync   revision=%s verified=%s" % (es.get("revision"), es.get("verified_at")))
print("comment    %s" % (d.get("comment") or "-"))
'
    ;;
  key)
    computer_json | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"].get("ssh_key_fingerprint"))'
    ;;
  ssh-host)
    computer_json | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"].get("ssh_hostname"))'
    ;;
  ssh)
    shift
    if [ "$#" -eq 0 ]; then
      exec ssh "${SSH_OPTS[@]}" "root@$(bash "${BASH_SOURCE[0]}" ssh-host)"
    fi
    on_computer "$*"
    ;;
  sops-token)
    on_holder "cd $REPO && . scripts/task/lib/paths.sh && sops -d --extract '[\"ai-services-shared-env\"]' \"\$(secret_file)\" | grep -c '^HOODY_TOKEN='"
    ;;
  ""|-h|--help|help)
    usage
    ;;
  *)
    echo "hoody: unknown command '$1'" >&2
    usage >&2
    exit 2
    ;;
esac
