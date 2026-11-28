#!/usr/bin/env bash
# lumi-control.sh — bounded maintenance/control surface for the small Debian
# VPS. This is deliberately a small command set, not a general shell: service
# status, Debian maintenance, vault sync, qmd indexing, clanker-backed Home
# Manager update/switch, and agent-facing facts.
set -euo pipefail

REPO="${NIXCONFIG_REPO:-$HOME/Documents/nixconfig}"
HOST_NAME="lumi"
VAULT_DIR="$HOME/vaults/personal"
VAULT_REMOTE="https://github.com/shaoyanji/Obsidian-Git-Sync.git"
QMD_INDEX="$REPO/scripts/task/qmd-docs-index.sh"

usage() {
  cat >&2 <<'USAGE'
usage: lumi-control.sh <command>

  status                 concise host, service, repo, memory, disk and agent state
  debian-status          Debian/package/security/tunnel maintenance facts
  debian-update          apt update plus noninteractive upgrade (operator/systemd lane)
  vault-sync             clone or fast-forward the canonical Obsidian-Git-Sync vault
  qmd-index              refresh the qmd vault collection after vault-sync
  hm-status              Home Manager checkout/profile state
  hm-switch              clanker-warm, bounded home-manager switch for the current checkout
  hm-update              fetch origin/main, fast-forward a clean main checkout, then hm-switch
  firecrawl-health       query the loopback firecrawl-local health endpoint
  zeroclaw-health        query the loopback ZeroClaw gateway health endpoint
USAGE
  exit 2
}

git_cred=(-c "credential.helper=!gh auth git-credential")

need_repo() {
  [ -d "$REPO/.git" ] || { echo "lumi-control: missing canonical checkout: $REPO" >&2; exit 1; }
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
    awk '$1 ~ /^(zeroclaw|agent-tmux|firecrawl-local|lumi-|qmd-)/ {printf "  %-42s %-10s %-10s %s\n", $1, $3, $4, substr($0, index($0,$5))}' || true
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

cmd_debian_status() {
  echo '== debian =='
  . /etc/os-release 2>/dev/null && print_kv os "$PRETTY_NAME"
  host_facts
  echo '== system services =='
  for unit in ssh tailscaled cloudflared-lumi unattended-upgrades nix-daemon; do
    print_kv "$unit" "$(systemctl is-active "$unit" 2>/dev/null || echo unknown)/$(systemctl is-enabled "$unit" 2>/dev/null || echo unknown)"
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

cmd_debian_update() {
  export DEBIAN_FRONTEND=noninteractive
  sudo -n apt-get update
  sudo -n apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade
  sudo -n apt-get -y autoremove
}

cmd_vault_sync() {
  mkdir -p "$HOME/vaults"
  if [ ! -d "$VAULT_DIR/.git" ]; then
    if [ -e "$VAULT_DIR" ] && [ -n "$(ls -A "$VAULT_DIR" 2>/dev/null)" ]; then
      echo "lumi-control: $VAULT_DIR exists and is not an empty git checkout" >&2
      exit 1
    fi
    rm -rf "$VAULT_DIR"
    git "${git_cred[@]}" clone "$VAULT_REMOTE" "$VAULT_DIR"
  else
    git -C "$VAULT_DIR" fetch origin
    dirty=$(git -C "$VAULT_DIR" status --porcelain)
    [ -z "$dirty" ] || { echo "lumi-control: vault has local changes; refusing pull" >&2; exit 1; }
    git -C "$VAULT_DIR" pull --ff-only
  fi
  printf 'vault %s\n' "$(git -C "$VAULT_DIR" log -1 --format='%h %s')"
}

cmd_qmd_index() {
  [ -d "$VAULT_DIR" ] || cmd_vault_sync
  QMD_BIN="$(command -v qmd 2>/dev/null || true)"
  export QMD_BIN
  bash "$QMD_INDEX" ensure vault
}

hm_assert_clean_ff() {
  need_repo
  cd "$REPO"
  dirty=$(git status --porcelain)
  [ -z "$dirty" ] || { echo "lumi-control: nixconfig checkout is dirty; refusing automatic update" >&2; exit 1; }
  branch=$(git branch --show-current)
  [ "$branch" = main ] || { echo "lumi-control: checkout branch is '$branch', not main; refusing automatic origin update" >&2; exit 1; }
}

cmd_hm_status() {
  need_repo
  repo_facts
  echo '== generations =='
  home-manager generations 2>/dev/null | sed -n '1,8p' || true
  echo '== activation package =='
  (cd "$REPO" && nix eval --raw ".?submodules=1#homeConfigurations.lumi.activationPackage") 2>/dev/null || true
  echo
}

cmd_hm_switch() {
  need_repo
  cd "$REPO"
  task clanker:closure -- 'homeConfigurations.lumi.activationPackage'
  # The imported closure carries the build products. Home Manager still links a
  # small user-environment derivation locally, so permit exactly that tiny
  # assembly step without changing lumi's standing max-jobs = 0 posture.
  NIX_CONFIG=$'max-jobs = 1\nbuilders =' home-manager switch --flake ".?submodules=1#$HOST_NAME"
}

cmd_hm_update() {
  hm_assert_clean_ff
  git fetch origin main
  git pull --ff-only origin main
  cmd_hm_switch
}

case "${1:-}" in
  status) cmd_status ;;
  debian-status) cmd_debian_status ;;
  debian-update) cmd_debian_update ;;
  vault-sync) cmd_vault_sync ;;
  qmd-index) cmd_qmd_index ;;
  hm-status) cmd_hm_status ;;
  hm-switch) cmd_hm_switch ;;
  hm-update) cmd_hm_update ;;
  firecrawl-health) firecrawl_health ;;
  zeroclaw-health) zeroclaw_health ;;
  *) usage ;;
esac
