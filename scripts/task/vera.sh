#!/usr/bin/env bash
set -euo pipefail

VPS_NAME="${VERA_VPS:-vera-elven-goddess}"
SSH_ALIAS="${VERA_SSH_ALIAS:-${VPS_NAME}.lt.internal}"
API_ORIGIN="${LT_API_ORIGIN:-https://app.liveterminal.ai}"
TOKEN_OUT="${LIVETERMINAL_TOKEN_OUT:-$HOME/.config/liveterminal/api-token}"

usage() {
  cat <<'USAGE'
usage: vera.sh <command> [args]

auth                 configure lt from the sops-rendered LiveTerminal token
cli                  install or update the lt CLI
ssh-config           refresh ~/.ssh/liveterminal.conf for vera
status               auth, VPS, SSH, resource and Nix state
probe                fixed SSH reachability/resource probe, no lt control-plane query
nix-hello            prove Vera can run nixpkgs#hello through its Nix caches
ssh [cmd...]         open a shell or run one command on vera
up                   install or repair single-user Nix on vera
gc                   run Nix garbage collection on vera
USAGE
  exit 2
}

die() {
  echo "vera: $*" >&2
  exit 1
}

lt_bin() {
  if [ -n "${LT_BIN:-}" ] && [ -x "$LT_BIN" ]; then
    printf '%s\n' "$LT_BIN"
  elif [ -x "$HOME/.local/bin/lt" ]; then
    printf '%s\n' "$HOME/.local/bin/lt"
  elif command -v lt >/dev/null 2>&1; then
    command -v lt
  else
    die "lt is missing; run task vera:cli first"
  fi
}

ssh_bin() {
  if [ -n "${VERA_SSH_BIN:-}" ]; then
    printf '%s\n' "$VERA_SSH_BIN"
  elif [ -x /usr/bin/ssh ]; then
    printf '%s\n' /usr/bin/ssh
  else
    command -v ssh || die "ssh is missing"
  fi
}

ssh_vera() {
  local ssh
  ssh="$(ssh_bin)"
  if [ "$#" -eq 0 ]; then
    exec "$ssh" -t "$SSH_ALIAS"
  fi
  "$ssh" -o BatchMode=yes "$SSH_ALIAS" "$@"
}

token_source() {
  local candidate
  for candidate in \
    ${LIVETERMINAL_TOKEN_FILE:+$LIVETERMINAL_TOKEN_FILE} \
    /run/secrets/liveterminal-api-token \
    ${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/secrets/liveterminal-api-token} \
    "$HOME/.config/sops-nix/secrets/liveterminal-api-token"; do
    [ -n "$candidate" ] || continue
    if [ -r "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

copy_token() {
  local src tmp
  src="$(token_source)" || die "liveterminal-api-token is not rendered; activate the Home Manager sops generation or set LIVETERMINAL_TOKEN_FILE"
  mkdir -p "$(dirname "$TOKEN_OUT")"
  chmod 700 "$(dirname "$TOKEN_OUT")"
  tmp="$TOKEN_OUT.tmp.$$"
  umask 077
  cat -- "$src" >"$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$TOKEN_OUT"
  printf 'token-file: %s (0600, copied from sops-rendered secret; not a symlink)\n' "$TOKEN_OUT"
}

select_account() {
  local lt account_json count account
  lt="$(lt_bin)"
  if [ -n "${LT_ACCOUNT:-}" ]; then
    account="$LT_ACCOUNT"
  else
    account_json="$("$lt" account list --json)"
    count="$(jq -r '.items | length' <<<"$account_json")"
    if [ "$count" = "1" ]; then
      account="$(jq -r '.items[0].id' <<<"$account_json")"
    else
      jq -r '.items[] | [.id,.name,.role] | @tsv' <<<"$account_json" >&2
      die "multiple or no LiveTerminal accounts; set LT_ACCOUNT=<accountId>"
    fi
  fi
  "$lt" account use "$account" >/dev/null
  printf 'account: %s\n' "$account"
}

write_ssh_config() {
  local lt
  lt="$(lt_bin)"
  "$lt" ssh-config --vps "$VPS_NAME"
}

cmd="${1:-}"
[ "$#" -gt 0 ] && shift
case "$cmd" in
  cli)
    if [ -x "$HOME/.local/bin/lt" ]; then
      "$HOME/.local/bin/lt" update
    else
      tmp="$(mktemp)"
      curl -fsSL https://get.liveterminal.ai/install.sh -o "$tmp"
      sh "$tmp"
      rm -f "$tmp"
    fi
    ;;
  auth)
    lt="$(lt_bin)"
    copy_token
    "$lt" auth configure --api-origin "$API_ORIGIN" --token-file "$TOKEN_OUT"
    select_account
    write_ssh_config
    "$lt" auth status
    ;;
  ssh-config)
    write_ssh_config
    ;;
  status)
    lt="$(lt_bin)"
    echo '== auth'
    "$lt" auth status
    echo '== vps'
    "$lt" vps list --json | jq -r '.items[] | [.name,.id,.state,((.confirmedResources.vcpus|tostring)+" vcpu"),((.confirmedResources.memoryMiB|tostring)+" MiB"),((.confirmedResources.rootDiskGiB|tostring)+" GiB")] | @tsv'
    echo '== ssh'
    ssh_vera 'printf "host=%s user=%s\n" "$(hostname)" "$(id -un)"; printf "cpu=%s mem_mib=" "$(nproc)"; awk "/MemTotal/{printf \"%d\", \$2/1024}" /proc/meminfo; printf "\n"; df -BG / | awk "NR==2{printf \"root=%s used=%s avail=%s use=%s\\n\", \$2,\$3,\$4,\$5}"; if [ -x "$HOME/.nix-profile/bin/nix" ]; then "$HOME/.nix-profile/bin/nix" --version; else echo "nix=absent"; fi'
    ;;
  probe)
    ssh_vera 'printf "host=%s user=%s\n" "$(hostname)" "$(id -un)"; printf "cpu=%s mem_mib=" "$(nproc)"; awk "/MemTotal/{printf \"%d\", \$2/1024}" /proc/meminfo; printf "\n"; df -BG / | awk "NR==2{printf \"root=%s used=%s avail=%s use=%s\\n\", \$2,\$3,\$4,\$5}"; if [ -x "$HOME/.nix-profile/bin/nix" ]; then "$HOME/.nix-profile/bin/nix" --version; else echo "nix=absent"; fi'
    ;;
  nix-hello)
    ssh_vera 'export PATH="$HOME/.nix-profile/bin:$PATH"; command -v nix >/dev/null 2>&1 || { echo "nix=absent" >&2; exit 1; }; nix run nixpkgs#hello'
    ;;
  ssh)
    ssh_vera "$@"
    ;;
  up)
    ssh_bin_path="$(ssh_bin)"
    "$ssh_bin_path" -o BatchMode=yes "$SSH_ALIAS" 'sh -s' <<'REMOTE'
set -eu
export PATH="$HOME/.nix-profile/bin:$PATH"
if ! command -v nix >/dev/null 2>&1; then
  echo "installing nix (single-user, no daemon)"
  curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install.sh
  sh /tmp/nix-install.sh --no-daemon >/tmp/nix-install.log 2>&1 || {
    tail -30 /tmp/nix-install.log
    exit 1
  }
fi
mkdir -p "$HOME/.config/nix" "$HOME/work" "$HOME/.cache/vera-jobs"
cat > "$HOME/.config/nix/nix.conf" <<'CONF'
experimental-features = nix-command flakes pipe-operators
substituters = https://cache.numtide.com https://shaoyanji.cachix.org https://nix-cache-edge.jisifu.workers.dev https://cache.nixos.org
trusted-public-keys = niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g= shaoyanji.cachix.org-1:3XUZGFcaq5bXFKwtCR+POG81Hh6WfTqf50Bmz4VHpj0= delphi.edge-1:SAQXl68hP2k5mhlWOIXCyQXFD1rVelBB22oTKQkFzwk= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
max-jobs = 4
cores = 1
sandbox = false
auto-optimise-store = true
min-free = 268435456
max-free = 1073741824
CONF
if ! grep -q 'nix single-user shell hook' "$HOME/.bashrc" 2>/dev/null; then
  if grep -q '^# If not running interactively' "$HOME/.bashrc" 2>/dev/null; then
    sed -i '/^# If not running interactively/i\
# >>> nix single-user shell hook >>>\
if [ -e "$HOME/.nix-profile/etc/profile.d/nix.sh" ]; then . "$HOME/.nix-profile/etc/profile.d/nix.sh"; fi\
# <<< nix single-user shell hook <<<' "$HOME/.bashrc"
  else
    cat >> "$HOME/.bashrc" <<'BASHRC'
# >>> nix single-user shell hook >>>
if [ -e "$HOME/.nix-profile/etc/profile.d/nix.sh" ]; then . "$HOME/.nix-profile/etc/profile.d/nix.sh"; fi
# <<< nix single-user shell hook <<<
BASHRC
  fi
fi
"$HOME/.nix-profile/bin/nix" --version
printf 'store_entries=%s\n' "$(find /nix/store -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
df -BG / | awk 'NR==2{printf "root=%s used=%s avail=%s use=%s\n", $2,$3,$4,$5}'
REMOTE
    ;;
  gc)
    ssh_vera 'export PATH="$HOME/.nix-profile/bin:$PATH"; nix-collect-garbage -d; df -BG / | awk "NR==2{printf \"root=%s used=%s avail=%s use=%s\\n\", \$2,\$3,\$4,\$5}"'
    ;;
  *)
    usage
    ;;
esac
