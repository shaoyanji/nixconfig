#!/usr/bin/env bash
# vera-dev.sh — the llm-agents.nix toolkit, run on vera from any fleet host.
#
# Vera is the fleet's offload box (4 vCPU / 8 GiB / 20 GiB, Ubuntu 24.04, single
# user Nix) and the only host that may install or run these packages: delphi has
# 2 OCPU and lumi 961 MiB. Every call hops this host -> lumi -> vera's
# LiveTerminal certificate; `vera.sh ssh` already owns that hop, so this script
# only builds the remote command line and hands it over.
#
# The flake is pinned to a rev. `github:numtide/llm-agents.nix` asks GitHub's API
# for the branch head on every run and vera's shared IP is rate limited (403);
# `git+https://...?rev=` clones instead, so it is both reachable and reproducible.
# `LLM_AGENTS_REV` or `LLM_AGENTS_FLAKE` override the pin.
#
# Subcommands:
#   list                  the catalogue: what runs, what it costs, what it is for
#   run TOOL [args...]    one package, stdin/stdout inherited
#   rtk ARGS...           rtk proxy: git, test, err, json, deps, gh, find, ...
#   fence ARGS...         run a command inside fence's sandbox (network off)
#   tty TOOL [args...]    allocate a terminal for a TUI (tuicr, agent-deck)
#   doctor                disk headroom, pin resolution, cache reachability
#
# Exit 9 = vera is low on disk (run `task vera:gc`); 2 = usage.
set -uo pipefail

self=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
vera_sh="$self/vera.sh"
rev=${LLM_AGENTS_REV:-557a17f7b72887c309f03487a8085bbf349127ba}
flake=${LLM_AGENTS_FLAKE:-"git+https://github.com/numtide/llm-agents.nix?rev=$rev"}
min_mib=${VERA_DEV_MIN_MIB:-2048}
# fence runs the sandboxed command through $SHELL. vera's .bashrc sources
# ~/.nix-profile, which the sandbox denies, so every bash run leaked
# "Permission denied" to stderr. /bin/sh reads no rc file at all.
fence_shell=${VERA_FENCE_SHELL:-/bin/sh}

usage() {
  cat >&2 <<'EOF'
usage: vera-dev.sh <command> [args]

  list                  the catalogue, with cost and verdict
  run TOOL [args...]    nix run <pinned flake>#TOOL on vera
  rtk ARGS...           rtk <args> on vera (git, test, err, json, deps, ...)
  fence [ARGS...]       fence <args> on vera; first arg may be the command
  tty TOOL [args...]    same as run, with a terminal allocated for a TUI
  userns [on|off]       show, enable or restore user namespaces (fence needs them)
  doctor                disk, pin and cache state

Exit 9 = low disk on vera (`task vera:gc`), 2 = usage.
EOF
}

# The remote side is a shell run by ssh: $HOME and $avail must expand THERE, so
# every static fragment is single-quoted here and only user arguments are escaped.
prelude='export PATH="$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:$PATH"'
guard='avail=$(df -Pm / | awk '"'"'NR==2{print $4}'"'"'); [ "${avail:-0}" -ge '"$min_mib"' ] || { echo "vera-dev: ${avail} MiB free on /, need '"$min_mib"' — task vera:gc" >&2; exit 9; }'
# bubblewrap needs unprivileged user namespaces. Ubuntu 24.04 ships
# kernel.apparmor_restrict_unprivileged_userns=1, which makes bwrap die with
# "setting up uid map: Permission denied" before it can sandbox anything.
userns_guard='unshare -Ur true 2>/dev/null || { echo "vera-dev: user namespaces are blocked on vera (apparmor_restrict_unprivileged_userns=1), so bwrap cannot sandbox — run: task vera:dev:userns on" >&2; exit 9; }'

# printf %q each argument so the remote shell receives it verbatim.
q() {
  local out='' a
  for a in "$@"; do out+=" $(printf '%q' "$a")"; done
  printf '%s' "${out# }"
}

# call <remote-command> [tty:0|1]
call() {
  local cmd=$1 tty=${2:-0}
  if [ "$tty" = 1 ]; then
    VERA_FORCE_TTY=1 bash "$vera_sh" ssh -- "$cmd"
  else
    bash "$vera_sh" ssh -- "$cmd"
  fi
}

# run_tool TOOL TTY PRE ARGS... — one nix run on vera, disk-guarded, optionally
# preceded by a capability test (PRE) that fails with a named repair.
run_tool() {
  local tool=$1 tty=$2 pre=$3; shift 3
  local attr="$flake#$tool" rest cmd
  [ -n "$tool" ] || { usage; exit 2; }
  rest=$(q "$@")
  cmd="$guard; $prelude"
  [ -n "$pre" ] && cmd="$cmd; $pre"
  if [ -n "$rest" ]; then
    cmd="$cmd; exec nix --quiet run $(printf '%q' "$attr") -- $rest"
  else
    cmd="$cmd; exec nix --quiet run $(printf '%q' "$attr")"
  fi
  call "$cmd" "$tty"
}

cmd_list() {
  cat <<'EOF'
Package        Cost     Verdict
rtk            small    STRONG  compress shell/test/git/json output before it enters context
fence          1.7 GiB  STRONG  run an untrusted command with network blocked
tuicr          27 MiB   HUMAN   diff-review TUI; needs a terminal (use tty), not an agent
claudebox      671 MiB  HUMAN   bubblewrap wrapper for a skip-permissions agent CLI
agent-deck     small    OVERLAP tmux agent orchestrator TUI; the steward already drives tmux
agent-manager  small    OVERLAP same shape, different keybindings
gnhf           256 MiB  OVERLAP autonomous agent loop; the panes and xs already own that
beads          294 MiB  OVERLAP in-repo issue tracker; kanban and xs turns are the record
backlog-md     small    OVERLAP same
gitnexus       small    OVERLAP code graph; .#knowledgeGraph and `task ops:kg` answer this
qmd            1.1 GiB  OVERLAP local hybrid search; the qmd skill already runs it
gno            2.0 GiB  OVERLAP knowledge engine with MCP; 2 GiB on a 20 GiB root
mindwalk       small    NOVELTY 3D replay of agent sessions; fun, not load-bearing
agentsview     small    ELSEWHERE reads local CLI logs; vera has none. See note below
ccusage        6 MiB    ELSEWHERE same
agent-browser  small    OVERLAP vera already runs 0.43.0 (task vera-lane.sh browser)
agent-desktop  small    ELSEWHERE needs a desktop session and an accessibility tree

ccusage/agentsview read the logs of the coding CLIs that produced the work, so
they belong on the host holding those logs — and shipping an agent's logs to a
VPS carries whatever the agent read. Not on vera by design.

Everything here is substitutable from cache.numtide.com: 16 of 17 arrive in
under 35 s with zero local builds. gno is the 2 GiB outlier that runs vera's
20 GiB root out of space.
EOF
}

cmd_doctor() {
  local cmd="$prelude; df -Pm / | awk 'NR==2{printf \"disk: %s MiB used of %s MiB, %s MiB free (%s)\n\", \$3, \$2, \$4, \$5}'; echo \"nix: \$(nix --version)\"; echo \"userns: \$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo absent) (0 = fence usable)\"; echo \"pin: $rev\""
  call "$cmd" 0
  printf 'flake: %s\n' "$flake"
  printf 'probe: nix eval --raw <flake>#rtk.name\n'
  bash "$vera_sh" ssh -- "$prelude; timeout 60 nix --quiet eval --raw $(printf '%q' "$flake#rtk.name") 2>&1 | tail -2"
}

cmd_userns() {
  case $1 in
    on)
      call "sudo -n sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0 && echo 'userns: enabled — transient; a reboot restores Ubuntu’s default (revert now with userns off)'" 0
      ;;
    off)
      call "sudo -n sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=1 && echo 'userns: restriction restored'" 0
      ;;
    *)
      call "$prelude; printf 'apparmor_restrict_unprivileged_userns=%s\n' \"\$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo absent)\"; unshare -Ur true 2>/dev/null && echo 'userns: usable — fence and claudebox can sandbox' || echo 'userns: blocked — fence and claudebox cannot sandbox'" 0
      ;;
  esac
}

case ${1:-} in
  list) cmd_list ;;
  run) shift; run_tool "${1:-}" 0 "" "${@:2}" ;;
  tty) shift; run_tool "${1:-}" 1 "" "${@:2}" ;;
  rtk) shift; run_tool rtk 0 "" "$@" ;;
  fence) shift; run_tool fence 0 "$userns_guard; export SHELL=$fence_shell" "$@" ;;
  userns) shift; cmd_userns "${1:-status}" ;;
  doctor) cmd_doctor ;;
  -h|--help|help) usage ;;
  *) usage; exit 2 ;;
esac