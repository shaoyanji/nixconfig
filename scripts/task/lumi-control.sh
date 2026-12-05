#!/usr/bin/env bash
# lumi-control.sh — bounded maintenance/control surface for the small Debian
# VPS. This is deliberately a small command set, not a general shell: service
# status, Debian maintenance, vault sync, qmd indexing, clanker-backed Home
# Manager update/switch, and agent-facing facts.
set -euo pipefail

REPO="${NIXCONFIG_REPO:-$HOME/Documents/nixconfig}"
REPO_REMOTE="https://github.com/shaoyanji/nixconfig"
# One remote, named once: the clone below and the drift check that accepts an
# existing checkout's origin compare against this same value, so a checkout whose
# origin moved is refused instead of matching a second, hand-copied constant. The
# overrides exist for tests/lumi-vault-sync, which cannot reach GitHub; an
# operator setting them is deliberately pointing the lane at another vault.
VAULT_DIR="${LUMI_VAULT_DIR:-$HOME/vaults/personal}"
VAULT_REMOTE="${LUMI_VAULT_REMOTE:-https://github.com/shaoyanji/Obsidian-Git-Sync.git}"
QMD_INDEX="$REPO/scripts/task/qmd-docs-index.sh"

# systemd lanes must fail closed rather than wait forever on a credential or
# confirmation prompt. `gh` is the credential broker for both private GitHub
# checkouts; the token itself is never printed or copied into this script.
export GIT_TERMINAL_PROMPT=0
export GH_PROMPT_DISABLED=1

usage() {
  cat >&2 <<'USAGE'
usage: lumi-control.sh <command>

  status                 concise host, service, repo, memory, disk and agent state
  debian-status          Debian/package/security/tunnel maintenance facts
  debian-update          apt update plus noninteractive upgrade (operator/systemd lane)
  sudoers-spec           print the canonical /etc/sudoers.d/90-devji content
  sudoers-apply          validate and install the narrowed devji sudo spec, then prove both directions
  backup-probe           read-only truth about the frieren 02:30 pull lane: pin, boundary, tar stream
  vault-sync             clone or fast-forward the canonical Obsidian-Git-Sync vault
  qmd-index              refresh the qmd vault and nixconfig collections after vault-sync
  hm-status              Home Manager checkout/profile state
  hm-switch              clanker-warm, bounded home-manager activation for the current clean checkout
  hm-update              fetch origin/main, fast-forward a clean main checkout, then hm-switch
  hm-gc                  expire user generations outside the three-day rollback window, then collect unreachable store paths
  maintenance-report     combined agent and Debian maintenance report
  firecrawl-health       query the loopback firecrawl-local health endpoint
  zeroclaw-health        query the loopback ZeroClaw gateway health endpoint
USAGE
  exit 2
}

# Reset any configured helper chain, then use exactly gh's helper. A stale or
# interactive helper must not become an undocumented credential path in a timer.
git_cred=(-c "credential.helper=" -c "credential.helper=!gh auth git-credential")

need_repo() {
  git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || { echo "lumi-control: missing canonical checkout: $REPO" >&2; exit 1; }
}

need_gh_auth() {
  if ! gh auth token >/dev/null 2>&1; then
    echo "lumi-control: gh has no GitHub token; run 'gh auth login' as the user before using the sync lanes" >&2
    exit 1
  fi
}

print_kv() { printf '%-24s %s\n' "$1" "$2"; }

host_facts() {
  print_kv host "$(hostname)"
  print_kv kernel "$(uname -sr)"
  print_kv uptime "$(uptime -p 2>/dev/null || uptime)"
  print_kv memory "$(free -h | awk '/^Mem:/ {print $3 " used / " $2 " total, " $7 " available"}')"
  print_kv disk_root "$(df -h / | awk 'NR==2 {print $3 " used / " $2 " total, " $4 " free (" $5 ")"}')"
  print_kv load "$(cat /proc/loadavg)"
}

user_service_facts() {
  systemctl --user list-units --type=service,timer --no-pager --no-legend 2>/dev/null |
    awk '$1 ~ /^(agent-tmux|fetch-us-proxy|firecrawl-local|lumi-|qmd-|traefik|zeroclaw)/ {desc=""; for (i=5; i<=NF; i++) desc=desc (i>5 ? " " : "") $i; printf "  %-42s %-10s %-10s %s\n", $1, $3, $4, desc}' || true
}

repo_facts() {
  need_repo
  print_kv repo "$REPO"
  print_kv branch "$(git -C "$REPO" branch --show-current 2>/dev/null || echo unknown)"
  print_kv head "$(git -C "$REPO" log -1 --format='%h %s' 2>/dev/null || echo unknown)"
  dirty=$(git -C "$REPO" status --porcelain 2>/dev/null | sed -n '1,3p')
  if [ -n "$dirty" ]; then print_kv repo_dirty "yes"; printf '%s\n' "$dirty" | sed 's/^/  /'; else print_kv repo_dirty "no"; fi
}

zeroclaw_health() {
  curl -fsS --max-time 5 http://127.0.0.1:42617/health 2>/dev/null || return 1
}

firecrawl_health() {
  curl -fsS --max-time 5 http://127.0.0.1:3002/health 2>/dev/null || return 1
}

cmd_status() {
  echo '== host =='
  host_facts
  echo '== repo =='
  repo_facts || true
  echo '== user services/timers =='
  user_service_facts
  echo '== agent endpoints =='
  if out=$(zeroclaw_health); then print_kv zeroclaw_gateway "ok $out"; else print_kv zeroclaw_gateway "unreachable"; fi
  if out=$(firecrawl_health); then print_kv firecrawl "ok $out"; else print_kv firecrawl "unreachable"; fi
  echo '== qmd =='
  if command -v qmd >/dev/null 2>&1; then qmd status 2>/dev/null | sed -n '1,12p' || true; else echo 'qmd not on PATH'; fi
}

cmd_maintenance_report() {
  cmd_status
  echo
  cmd_debian_status
}

cmd_hm_gc() {
  # Root-run GC cannot see this user's XDG profiles, so expiry must run here.
  home-manager expire-generations '-3 days'
  nix-env --delete-generations 3d
  nix-collect-garbage
}

cmd_debian_status() {
  echo '== debian =='
  # shellcheck source=/dev/null
  . /etc/os-release 2>/dev/null && print_kv os "$PRETTY_NAME"
  print_kv user_linger "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || echo unknown)"
  if sudo -n true 2>/dev/null; then print_kv passwordless_sudo ok; else print_kv passwordless_sudo missing; fi
  if gh auth status >/dev/null 2>&1; then print_kv gh_credential_broker ok; else print_kv gh_credential_broker missing; fi
  host_facts
  echo '== system services =='
  for unit in ssh tailscaled cloudflared-lumi unattended-upgrades nix-daemon; do
    # `linked` is a valid enablement state but exits nonzero on Debian's
    # systemctl; keep the emitted state instead of appending a bogus unknown.
    active=$(systemctl is-active "$unit" 2>/dev/null || true)
    enabled=$(systemctl is-enabled "$unit" 2>/dev/null || true)
    print_kv "$unit" "${active:-unknown}/${enabled:-unknown}"
  done
  echo '== failed system units =='
  systemctl list-units --failed --no-pager --no-legend 2>/dev/null || true
  echo '== apt =='
  print_kv upgradable "$(apt list --upgradable 2>/dev/null | awk 'NR>1 {n++} END {print n+0}') packages"
  print_kv security_upgrades "$(apt list --upgradable 2>/dev/null | awk 'NR>1 && /security/ {n++} END {print n+0}') packages"
  print_kv unattended_upgrades "$(systemctl is-active unattended-upgrades 2>/dev/null || echo inactive)"
  echo '== tunnel/network =='
  tailscale status --peers=false 2>/dev/null | sed -n '1,8p' || true
}

# The one sudoers spec, rendered here so the live file at
# /etc/sudoers.d/90-devji is never a hand-edited fact. `env` is deliberately
# absent from the grant: permitting /usr/bin/env under sudo is a full root
# shell. DEBIAN_FRONTEND crosses env_reset through the env_keep line instead.
# /usr/bin/true keeps `sudo -n true` a truthful probe of the lane; it
# escalates nothing. The pinned tar is the lumi backup pull lane (hosts/lumi.nix
# "Backup feasibility"): frieren runs it over ssh and the stream lands only in
# the encrypted restic repository. Arguments are pinned verbatim — apt's own options
# (APT::Update::Pre-Invoke and friends) are shell-as-root otherwise.
sudoers_spec() {
  cat <<'SPEC'
# devji's passwordless sudo is exactly lumi-control's Debian maintenance lane.
# Canonical source: nixconfig scripts/task/lumi-control.sh (sudoers-spec) —
# never hand-edit; install with `lumi-control sudoers-apply`.
devji ALL=(root) NOPASSWD: /usr/bin/true, /usr/bin/apt-get update, /usr/bin/apt-get -y -o Dpkg\:\:Options\:\:\=--force-confdef -o Dpkg\:\:Options\:\:\=--force-confold upgrade, /usr/bin/apt-get -y autoremove, /usr/bin/tar -cz -C / --ignore-failed-read etc/nix etc/cloudflared etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub var/lib/tailscale home/devji/.zeroclaw home/devji/vaults/personal home/devji/.config home/devji/.ssh/authorized_keys
Defaults:devji env_keep += "DEBIAN_FRONTEND"
SPEC
}

cmd_sudoers_spec() {
  sudoers_spec
}

cmd_backup_probe() {
  # Read-only truth about lumi's half of the frieren 02:30 pull lane. Exit 0
  # only when the tar stream actually flows; anything less is exit 1 with the
  # first failing layer named, so a timer or an agent can gate on it.
  # sudo -k first: a live timestamp cache would let the negative probe pass on
  # cache rather than on the spec, so every measurement below is spec-only.
  sudo -k 2>/dev/null
  if sudo -n true 2>/dev/null; then
    print_kv probe-positive "pass — sudo -n true"
  else
    print_kv probe-positive "FAIL — even the baseline pin is absent"
    exit 1
  fi
  if sudo -n id >/dev/null 2>&1; then
    print_kv probe-negative "FAIL — sudo -n id runs as root; the boundary is broken"
    exit 1
  fi
  print_kv probe-negative "pass — sudo -n id refused"
  # sudo -n -l is non-interactive once any NOPASSWD entry exists, so the live
  # pin is directly readable — no root read of the fragment needed.
  if sudo -n -l 2>/dev/null | grep -qF '/usr/bin/tar -cz'; then
    print_kv tar-lane-in-pin "yes — the revision is live"
  else
    print_kv tar-lane-in-pin "NO — live pin predates the tar lane"
    print_kv lane-state "BLOCKED — operator: bash scripts/task/lumi-control.sh sudoers-apply"
    exit 1
  fi
  # The pin check above is a substring read: it proves the live pin carries A
  # tar lane, not THE lane. sudo matches argv exactly, so a stale revision
  # whose path list differs would pass that check and then fail the stream
  # test for the wrong reason — the verdict would read "stream broke" when the
  # truth is "pin drift". Compare the live argv against the canonical spec
  # token-for-token first; drift is its own verdict with the operator act named.
  spec_lane=$(sudoers_spec | grep -o '/usr/bin/tar -cz.*' | head -1)
  live_lane=$(sudo -n -l 2>/dev/null | grep -o '/usr/bin/tar -cz[^,]*' | head -1)
  # sudo -l line-wraps and may comma-terminate; both forms normalize to one
  # whitespace shape before the comparison.
  norm() { printf '%s' "$1" | tr -s '[:space:]' ' ' | sed 's/,$//; s/^ //; s/ $//'; }
  if [ "$(norm "$live_lane")" != "$(norm "$spec_lane")" ]; then
    print_kv pin-drift "FAIL — live tar argv != canonical spec"
    print_kv live-pin "${live_lane:-<unreadable>}"
    print_kv lane-state "BLOCKED — operator: bash scripts/task/lumi-control.sh sudoers-apply"
    exit 1
  fi
  print_kv pin-drift "none — live pin is the canonical spec"
  # The stream itself: exactly what frieren pulls, so bytes here mean the lane
  # is live. wc -c keeps the archive off disk. The lane text is extracted from
  # the spec itself rather than duplicated — one truth, drift impossible;
  # and the drift gate above proves the spec argv IS the live argv here.
  # The split into argv words is deliberate: the lane is a command plus
  # arguments, and quoting would make sudo look for one binary literally named
  # "/usr/bin/tar -cz ...". The array keeps the split and satisfies shellcheck.
  tar_lane="$spec_lane"
  read -r -a tar_argv <<<"$tar_lane"
  bytes=$(sudo -n "${tar_argv[@]}" 2>/dev/null | wc -c)
  if [ "$bytes" -gt 1000000 ]; then
    print_kv tar-stream "${bytes} bytes — the lane is LIVE"
    print_kv lane-state "ready for the 02:30 pull"
    exit 0
  fi
  print_kv tar-stream "FAIL — ${bytes} bytes (pin present but the stream broke)"
  exit 1
}

cmd_sudoers_apply() {
  # /usr/sbin is deliberately absent from the systemd lane PATH, so a bare
  # command -v cannot see visudo there.
  visudo=""
  for candidate in /usr/sbin/visudo /usr/bin/visudo; do
    [ -x "$candidate" ] && visudo="$candidate" && break
  done
  [ -n "$visudo" ] || visudo=$(command -v visudo 2>/dev/null || true)
  [ -n "$visudo" ] || { echo "lumi-control: visudo not found" >&2; exit 1; }
  spec_tmp=$(mktemp)
  trap 'rm -f "$spec_tmp"' EXIT
  sudoers_spec >"$spec_tmp"
  "$visudo" -cf "$spec_tmp" >/dev/null || { echo "lumi-control: rendered spec fails visudo syntax check; not installing" >&2; exit 1; }
  # Installing needs the pre-narrowing broad grant (or root through any other
  # path): after the narrow spec lands, this exact install command is no
  # longer inside it. That is the point, not a bug — a later spec revision is
  # a deliberate root act, never something a devji process can do itself. The
  # install therefore runs WITHOUT -n: once the narrowed spec is live a
  # revision can only proceed by the operator typing the password, which is
  # precisely the deliberateness the design wants. Non-interactive callers
  # (timers, agents) must never run sudoers-apply.
  sudo install -m 0440 -o root -g root "$spec_tmp" /etc/sudoers.d/90-devji
  # Verify the boundary in both directions before reporting success: the
  # probe and one pinned shape must pass, a bare root command must fail.
  # The -k is load-bearing: the interactive install just primed sudo's
  # timestamp cache, and within that window `sudo -n id` would pass on the
  # cached credential through the %sudo group rule rather than on the spec —
  # the negative test would convict a correct install.
  sudo -k
  sudo -n true || { echo "lumi-control: post-install probe sudo -n true failed" >&2; exit 1; }
  if sudo -n id >/dev/null 2>&1; then
    echo "lumi-control: post-install negative test failed — sudo -n id still runs as root" >&2
    exit 1
  fi
  echo 'sudoers: /etc/sudoers.d/90-devji installed from the canonical spec (probe pass, negative test pass)'
}

cmd_debian_update() {
  # The inline assignment rides through sudo because the sudoers spec keeps
  # DEBIAN_FRONTEND (env_keep); `sudo env …` would need /usr/bin/env in the
  # grant, which is a root shell in a trench coat.
  DEBIAN_FRONTEND=noninteractive sudo -n apt-get update
  DEBIAN_FRONTEND=noninteractive sudo -n apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade
  DEBIAN_FRONTEND=noninteractive sudo -n apt-get -y autoremove
}

cmd_vault_sync() {
  need_gh_auth
  mkdir -p "$HOME/vaults"
  if [ ! -d "$VAULT_DIR/.git" ]; then
    if [ -e "$VAULT_DIR" ] && [ -n "$(ls -A "$VAULT_DIR" 2>/dev/null)" ]; then
      echo "lumi-control: $VAULT_DIR exists and is not an empty git checkout" >&2
      exit 1
    fi
    rm -rf "$VAULT_DIR"
    git "${git_cred[@]}" clone --branch main --single-branch "$VAULT_REMOTE" "$VAULT_DIR"
  else
    remote=$(git -C "$VAULT_DIR" remote get-url origin 2>/dev/null || true)
    case "$remote" in
      "${VAULT_REMOTE%.git}" | "${VAULT_REMOTE%.git}.git") ;;
      *)
        echo "lumi-control: $VAULT_DIR origin is '$remote', not the canonical Obsidian-Git-Sync remote" >&2
        exit 1
        ;;
    esac
    branch=$(git -C "$VAULT_DIR" branch --show-current)
    [ "$branch" = main ] || { echo "lumi-control: vault branch is '$branch', not main; refusing automatic sync" >&2; exit 1; }
    dirty=$(git -C "$VAULT_DIR" status --porcelain)
    [ -z "$dirty" ] || { echo "lumi-control: vault has local changes; refusing pull" >&2; exit 1; }
    git "${git_cred[@]}" -C "$VAULT_DIR" fetch origin main
    if ! git -C "$VAULT_DIR" merge-base --is-ancestor HEAD origin/main; then
      echo "lumi-control: vault main is ahead of or diverged from origin/main; refusing automatic sync" >&2
      exit 1
    fi
    # Explicit merge avoids the checkout's pull.rebase user config: this lane is
    # fast-forward-only, never an automatic rebase of local commits.
    git -C "$VAULT_DIR" merge --ff-only origin/main
  fi
  printf 'vault %s\n' "$(git -C "$VAULT_DIR" log -1 --format='%h %s')"
}

cmd_qmd_index() {
  need_repo
  [ -d "$VAULT_DIR/.git" ] || cmd_vault_sync
  QMD_BIN="$(command -v qmd 2>/dev/null || true)"
  export QMD_BIN
  # qmd-docs-index.sh derives REPO with `git rev-parse`; systemd's default
  # working directory is $HOME, which is not a git checkout. Pin the working
  # directory instead of depending on however the command was invoked.
  # The agent's memory instructions name both `vault` and `nixconfig`. `all`
  # registers both in one qmd update; the optional blog collection is skipped
  # with a warning on this cloud host because that checkout is absent.
  (cd "$REPO" && bash "$QMD_INDEX" ensure all)
}

hm_assert_clean_tree() {
  need_repo
  cd "$REPO"
  dirty=$(git status --porcelain)
  # Clanker builds `git archive HEAD`; activating a dirty working tree beside
  # that imported closure would make the remote proof and the local result two
  # different configurations.
  [ -z "$dirty" ] || { echo "lumi-control: nixconfig checkout is dirty; refusing clanker-backed activation" >&2; exit 1; }
}

hm_align_submodule_checkouts() {
  need_repo
  cd "$REPO"
  local path desired actual dirty
  while read -r _ path; do
    [ -n "$path" ] || continue
    desired=$(git ls-tree HEAD "$path" | awk '$2 == "commit" {print $3; exit}')
    [ -n "$desired" ] || continue
    git -C "$path" rev-parse --git-dir >/dev/null 2>&1 || continue
    actual=$(git -C "$path" rev-parse HEAD 2>/dev/null || true)
    [ -n "$actual" ] || continue
    [ "$actual" != "$desired" ] || continue
    dirty=$(git -C "$path" status --porcelain 2>/dev/null || true)
    [ -z "$dirty" ] || { echo "lumi-control: submodule $path has local changes; refusing automatic checkout alignment" >&2; exit 1; }
    if ! git -C "$path" cat-file -e "$desired^{commit}" 2>/dev/null; then
      git "${git_cred[@]}" -C "$path" fetch --quiet origin || {
        echo "lumi-control: could not fetch the $path gitlink; refusing automatic checkout alignment" >&2
        exit 1
      }
    fi
    git -C "$path" merge-base --is-ancestor "$actual" "$desired" || {
      echo "lumi-control: submodule $path is not a fast-forward to HEAD's gitlink; refusing automatic checkout alignment" >&2
      exit 1
    }
  done < <(git config --file .gitmodules --get-regexp '^submodule\..*\.path$' 2>/dev/null || true)
  if ! git "${git_cred[@]}" submodule update --init --recursive; then
    echo "lumi-control: could not align submodule checkout(s) with HEAD's gitlinks" >&2
    exit 1
  fi
}

hm_assert_main_can_ff() {
  hm_assert_clean_tree
  branch=$(git branch --show-current)
  [ "$branch" = main ] || { echo "lumi-control: checkout branch is '$branch', not main; refusing automatic origin update" >&2; exit 1; }
  # `remote get-url` expands insteadOf transport rewrites; the configured URL
  # is the identity this lane is asserting.
  remote=$(git config --get remote.origin.url 2>/dev/null || true)
  case "$remote" in
    "$REPO_REMOTE"|"$REPO_REMOTE.git") ;;
    *)
      echo "lumi-control: nixconfig origin is '$remote', not the canonical $REPO_REMOTE remote; refusing automatic update" >&2
      exit 1
      ;;
  esac
  need_gh_auth
  git "${git_cred[@]}" fetch origin main
  if ! git merge-base --is-ancestor HEAD origin/main; then
    echo "lumi-control: main is ahead of or diverged from origin/main; refusing automatic update" >&2
    exit 1
  fi
}

cmd_hm_status() {
  need_repo
  repo_facts
  echo '== generations =='
  home-manager generations 2>/dev/null | sed -n '1,8p' || true
  echo '== nix profile generations =='
  nix-env --list-generations 2>/dev/null | tail -8 || true
  echo '== activation package =='
  (cd "$REPO" && nix eval --raw ".?submodules=1#homeConfigurations.lumi.activationPackage") 2>/dev/null || true
  echo
}

hm_build_and_activate() {
  activation="$1"
  cd "$REPO"
  task clanker:closure -- 'homeConfigurations.lumi.activationPackage'
  if [ ! -x "$activation/activate" ]; then
    echo "lumi-control: clanker completed but $activation is not present in the local store" >&2
    exit 1
  fi
  # Legacy nix-env profiles cannot activate under max-jobs = 0: `nix-env -i`
  # always realizes a builtin buildenv user-environment locally. Modern
  # `nix profile` installs an already-realized home-path as profile metadata.
  # Convert with the current generation when one exists, not the unactivated
  # new one: if activation later fails, the user's profile still matches the
  # generation that was already live. First activation has no current home-path
  # and falls back to the imported closure. Lumi's profile is intentionally
  # just home-manager-path; this is not a general nix-env migration.
  if [ ! -e "$HOME/.nix-profile/manifest.json" ]; then
    current_gen=$(readlink -e "$HOME/.local/state/nix/profiles/home-manager" 2>/dev/null || true)
    if [ -n "$current_gen" ] && [ -e "$current_gen/home-path" ]; then
      nix profile add "$current_gen/home-path"
    else
      nix profile add "$activation/home-path"
    fi
  fi
  # Activate the exact activationPackage closure clanker built. This avoids a
  # second, potentially version-mismatched home-manager CLI build path and keeps
  # lumi at its standing max-jobs = 0 posture: evaluation happens locally, but
  # package assembly does not.
  NIX_CONFIG=$'max-jobs = 0\nbuilders =' "$activation/activate"
}

cmd_hm_switch() {
  hm_assert_clean_tree
  cd "$REPO"
  activation=$(nix eval --raw '.?submodules=1#homeConfigurations.lumi.activationPackage')
  hm_build_and_activate "$activation"
}

cmd_hm_update() {
  hm_align_submodule_checkouts
  hm_assert_main_can_ff
  # Explicit merge, not `git pull`: roles/lean sets pull.rebase=true, while this
  # lane is defined strictly as a fast-forward of origin/main.
  git merge --ff-only origin/main
  # A parent fast-forward can move only the gitlink. Align the initialized,
  # clean submodule checkouts before hm-switch's dirty-tree proof; local or
  # non-fast-forward submodule state still refuses the lane.
  hm_align_submodule_checkouts
  hm_assert_clean_tree
  activation=$(nix eval --raw '.?submodules=1#homeConfigurations.lumi.activationPackage')
  current_gen=$(readlink -e "$HOME/.local/state/nix/profiles/home-manager" 2>/dev/null || true)
  if [ -n "$current_gen" ] && [ "$activation" = "$current_gen" ]; then
    echo "lumi-control: Home Manager is already at $activation; no clanker build needed"
    exit 0
  fi
  hm_build_and_activate "$activation"
}

case "${1:-}" in
  status) cmd_status ;;
  debian-status) cmd_debian_status ;;
  debian-update) cmd_debian_update ;;
  sudoers-spec) cmd_sudoers_spec ;;
  sudoers-apply) cmd_sudoers_apply ;;
  backup-probe) cmd_backup_probe ;;
  vault-sync) cmd_vault_sync ;;
  qmd-index) cmd_qmd_index ;;
  hm-status) cmd_hm_status ;;
  hm-switch) cmd_hm_switch ;;
  hm-update) cmd_hm_update ;;
  hm-gc) cmd_hm_gc ;;
  maintenance-report) cmd_maintenance_report ;;
  firecrawl-health) firecrawl_health ;;
  zeroclaw-health) zeroclaw_health ;;
  *) usage ;;
esac
