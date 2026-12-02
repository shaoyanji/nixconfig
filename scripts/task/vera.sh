#!/usr/bin/env bash
# vera.sh — drive the LiveTerminal VPS from ANY fleet host.
#
# Vera has no Tailscale and no public ssh; it is reached only through LiveTerminal
# (`lt`), and `lt` is a glibc-dynamic binary that NixOS cannot execute (no stub-ld):
# `task vera:cli` on delphi dies with "This build cannot run on this OS". So `lt`
# and the LiveTerminal identity live on lumi, and every other host must hop.
#
# This script owns that hop. When `lt` is absent locally it runs the lt command on
# LT_HOST (default lumi) and runs the vera ssh there too, with arguments re-quoted
# per hop, so `task vera:ssh -- 'nix --version'` behaves the same on delphi, eisen
# or frieren. When `lt` IS present (on lumi) nothing changes: it runs locally.
#
# Repairs are two, and both are documented in the `vera-access` skill:
#   * token expiry (90 days)  -> new `liveterminal.api_token` in sops, then vera:auth
#   * VPS expiry (~1 year)    -> new LiveTerminal VPS, update VERA_VPS + inventory
set -euo pipefail

VPS_NAME="${VERA_VPS:-vera-elven-goddess}"
SSH_ALIAS="${VERA_SSH_ALIAS:-${VPS_NAME}.lt.internal}"
API_ORIGIN="${LT_API_ORIGIN:-https://app.liveterminal.ai}"
TOKEN_OUT="${LIVETERMINAL_TOKEN_OUT:-$HOME/.config/liveterminal/api-token}"

# The host that owns lt and the LiveTerminal identity.
LT_HOST="${LT_HOST:-lumi}"
LT_REMOTE_BIN="${LT_REMOTE_BIN:-/home/devji/.local/bin/lt}"
LT_REMOTE_HOME="${LT_REMOTE_HOME:-/home/devji}"
LT_REMOTE_TOKEN="${LT_REMOTE_TOKEN:-/home/devji/.config/liveterminal/api-token}"

usage() {
  cat <<'USAGE'
usage: vera.sh <command> [args]

auth                 configure lt from the sops-rendered LiveTerminal token
cli                  install or update the lt CLI (on LT_HOST when lt cannot run here)
ssh-config           refresh the generated LiveTerminal SSH alias for vera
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

lt_local() {
  [ -x "${LT_BIN:-$HOME/.local/bin/lt}" ] || command -v lt >/dev/null 2>&1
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

# Quote for the far side of one ssh hop.
q() { printf '%q ' "$@"; }

# Run lt here when it can run here, otherwise on LT_HOST.
lt_run() {
  if lt_local; then
    local b
    b="$(lt_bin)"
    "$b" "$@"
  else
    ssh -o BatchMode=yes "$LT_HOST" "$LT_REMOTE_BIN $(q "$@")"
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

# ssh to vera, hopping through LT_HOST when this host has no lt. Arguments are
# re-quoted for the second hop; stdin is passed through untouched so `up` can
# stream its script into vera.
ssh_vera() {
  local far
  # -F pins lumi's USER config (which includes the generated liveterminal.conf) and
  # skips /etc/ssh/ssh_config, whose line 53 ("gssapiauthentication") prints an
  # "Unsupported option" warning on every hop — noise in any captured output.
  far_tty=""
  [ "${VERA_FORCE_TTY:-0}" = 1 ] && far_tty="-tt "
  far="ssh ${far_tty}-F $LT_REMOTE_HOME/.ssh/config -o BatchMode=yes -o LogLevel=ERROR $(q "$SSH_ALIAS")"
  if [ "$#" -gt 0 ]; then
    far="$far$(q "$@")"
  fi
  # -t for an interactive shell (no command) or when VERA_FORCE_TTY=1 asks for a
  # TUI that needs a terminal even though a command follows. An array keeps the
  # empty case from leaving a blank argument behind.
  local -a topt=()
  if [ "${VERA_FORCE_TTY:-0}" = 1 ]; then
    # -tt, not -t: -t only asks for a terminal when stdin already is one, which
    # is never true for a piped task. -tt forces the allocation.
    topt=(-tt)
  elif [ "$#" -eq 0 ]; then
    topt=(-t)
  fi
  if lt_local; then
    if [ "$#" -eq 0 ]; then
      exec "$(ssh_bin)" "${topt[@]}" "$SSH_ALIAS"
    fi
    exec "$(ssh_bin)" "${topt[@]}" -o BatchMode=yes "$SSH_ALIAS" "$@"
  fi
  if [ "$#" -eq 0 ]; then
    exec "$(ssh_bin)" "${topt[@]}" -o BatchMode=yes "$LT_HOST" "$far"
  fi
  exec "$(ssh_bin)" "${topt[@]}" -o BatchMode=yes "$LT_HOST" "$far"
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
  if lt_local; then
    mkdir -p "$(dirname "$TOKEN_OUT")"
    chmod 700 "$(dirname "$TOKEN_OUT")"
    tmp="$TOKEN_OUT.tmp.$$"
    umask 077
    cat -- "$src" >"$tmp"
    chmod 600 "$tmp"
    mv -f "$tmp" "$TOKEN_OUT"
    printf 'token-file: %s (0600, copied from sops-rendered secret; not a symlink)\n' "$TOKEN_OUT"
    return 0
  fi
  # lt runs on LT_HOST, so the token must live there too.
  local remote_dir="${LT_REMOTE_TOKEN%/*}"
  ssh -o BatchMode=yes "$LT_HOST" \
    "umask 077; mkdir -p '$remote_dir' && chmod 700 '$remote_dir' && cat > '$LT_REMOTE_TOKEN' && chmod 600 '$LT_REMOTE_TOKEN'" <"$src"
  printf 'token-file: %s on %s (0600, from this host sops-rendered secret)\n' "$LT_REMOTE_TOKEN" "$LT_HOST"
}

select_account() {
  local account_json count account
  if [ -n "${LT_ACCOUNT:-}" ]; then
    account="$LT_ACCOUNT"
  else
    account_json="$(lt_run account list --json)"
    count="$(jq -r '.items | length' <<<"$account_json")"
    if [ "$count" = "1" ]; then
      account="$(jq -r '.items[0].id' <<<"$account_json")"
    else
      jq -r '.items[] | [.id,.name,.role] | @tsv' <<<"$account_json" >&2
      die "multiple or no LiveTerminal accounts; set LT_ACCOUNT=<accountId>"
    fi
  fi
  lt_run account use "$account" >/dev/null
  printf 'account: %s\n' "$account"
}

write_ssh_config() {
  lt_run ssh-config --vps "$VPS_NAME"
  lt_local || printf 'note: alias written on %s (that is where the identity lives); vera.sh hops there automatically\n' "$LT_HOST"
}

cmd="${1:-}"
[ "$#" -gt 0 ] && shift
case "$cmd" in
  cli)
    if lt_local; then
      if [ -x "$HOME/.local/bin/lt" ]; then
        "$HOME/.local/bin/lt" update
      else
        tmp="$(mktemp)"
        curl -fsSL https://get.liveterminal.ai/install.sh -o "$tmp"
        sh "$tmp"
        rm -f "$tmp"
      fi
    else
      # glibc-dynamic binary: NixOS cannot exec it, so install it where it can run.
      printf 'lt cannot run on this host (NixOS has no stub-ld); managing lt on %s\n' "$LT_HOST"
      ssh -o BatchMode=yes "$LT_HOST" "if [ -x $LT_REMOTE_BIN ]; then $LT_REMOTE_BIN update; else t=\$(mktemp) && curl -fsSL https://get.liveterminal.ai/install.sh -o \$t && sh \$t && rm -f \$t; fi"
    fi
    ;;
  auth)
    copy_token
    lt_run auth configure --api-origin "$API_ORIGIN" --token-file "$(lt_local && printf '%s' "$TOKEN_OUT" || printf '%s' "$LT_REMOTE_TOKEN")"
    select_account
    write_ssh_config
    lt_run auth status
    ;;
  ssh-config)
    write_ssh_config
    ;;
  status)
    echo '== auth'
    lt_run auth status
    echo '== vps'
    lt_run vps list --json | jq -r '.items[] | [.name,.id,.state,((.confirmedResources.vcpus|tostring)+" vcpu"),((.confirmedResources.memoryMiB|tostring)+" MiB"),((.confirmedResources.rootDiskGiB|tostring)+" GiB")] | @tsv'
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
    ssh_vera 'sh -s' <<'REMOTE'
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