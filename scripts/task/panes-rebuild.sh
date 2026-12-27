#!/usr/bin/env bash
# panes-rebuild — rebuild the agent session from the compiled pane roster.
#
# The roster is data: `[panes]` in inventory.toml, compiled and validated to
# `.#inventory.panes` by lib/inventory.nix. It carries the window order, the
# agent each window runs, the host it runs on, and — for a remote window — the
# tmux session to attach-or-create. No address is spelled anywhere in this
# script: the ssh target and port come off the host row, so a moved host is one
# inventory edit and the session follows. A window whose host is only reachable
# through another host carries `via` plus the `alias` that resolves there, and
# the command becomes two hops instead of one guessed address.
#
#   panes-rebuild.sh [plan|apply]     # default plan; APPLY=1 also means apply
#
# plan prints the exact tmux/ssh command per window and whether the session
# already exists — the dry run that says what would happen. apply creates the
# session and its windows in roster order, then reports every pane through
# scripts/task/pane-watch.sh as BUSY, IDLE or DEAD. Only BUSY is trusted: IDLE
# is an agent that came up and has no turn running, so its work has not started,
# and a window existing proves nothing at all.
#
# Env: APPLY=1 (apply), RECREATE=1 (kill a live session first — destructive),
#      VERIFY_S= (seconds to wait for the panes to come up, default 20).
# Exit: 0 planned, or rebuilt with no dead pane · 1 a pane never came up ·
#       2 usage or roster invalid · 3 the session already exists · 4 this is not
#       the roster's host.
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"

die() { printf 'panes-rebuild: %s\n' "$*" >&2; exit "${2:-2}"; }
command -v tmux >/dev/null || die "tmux is not on PATH"
command -v nix >/dev/null || die "nix is not on PATH"
command -v jq >/dev/null || die "jq is not on PATH"

# A cron or tool shell inherits no TMUX_TMPDIR, and without it every capture
# reads UNKNOWN while the server is alive.
export TMUX_TMPDIR="${TMUX_TMPDIR:-/run/user/1000}"

mode=${1:-plan}
[ "${APPLY:-0}" = "1" ] && mode=apply
case "$mode" in plan | apply) ;; *) die "usage: panes-rebuild.sh [plan|apply]" ;; esac

roster=$(nix eval --json .#inventory.panes 2>/dev/null) ||
  die "cannot read .#inventory.panes (the flake eval failed; run \`nix eval --json .#inventory.panes\` to see why)"
session=$(jq -r '.session // ""' <<<"$roster")
roster_host=$(jq -r '.host // ""' <<<"$roster")
[ -n "$session" ] || die "the roster declares no session"
mapfile -t windows < <(jq -c '.windows | sort_by(.window)[]' <<<"$roster")
[ "${#windows[@]}" -gt 0 ] || die "the roster declares no windows"

me=$(hostname -s)
[ "$roster_host" = "$me" ] ||
  printf 'panes-rebuild: %s belongs to %s, not %s — this prints the plan only\n' \
    "$session" "$roster_host" "$me" >&2
if [ "$mode" = apply ] && [ "$roster_host" != "$me" ]; then
  printf 'panes-rebuild: the session belongs to %s; run this there\n' "$roster_host" >&2
  exit 4
fi

# One line of plan per window: index, name, host, and the argv tmux will run.
# The command string is quoted once here, with printf %q, for /bin/sh — the
# apply step hands it to a launcher script, so the pane's own shell (nushell)
# never parses it.
declare -a plan
unproven=0
absent=0
declared_csv=""
absent_csv=""
for w in "${windows[@]}"; do
  idx=$(jq -r '.window' <<<"$w")
  name=$(jq -r '.name' <<<"$w")
  host=$(jq -r '.host' <<<"$w")
  dir=$(jq -r '.dir // ""' <<<"$w")
  cmd=$(jq -r '.command' <<<"$w")
  target=$(jq -r '.target' <<<"$w")
  dir="${dir/#\~/$HOME}"
  # Every agent pane carries AGENT_SESSION=<lane>, the marker
  # scripts/task/lib/agent-gate.sh refuses on (flake/policies.nix#side-effect-tasks-source-the-gate).
  # An `env` prefix, not `VAR=x cmd`: it parses the same under sh, bash and
  # `nu -c`, and on the far side of an ssh hop.
  lane=${name//[^A-Za-z0-9_.-]/-}
  cmd="env AGENT_SESSION=$lane $cmd"
  [ -n "$dir" ] || die "window $idx ('$name') has no directory"
  declared_csv="${declared_csv:+$declared_csv,}$idx"
  # One compiled answer, not three booleans re-read here: lib/inventory.nix
  # ranks the transports absent › local › unproven › ssh.
  status=$(jq -r '.status' <<<"$w")
  case "$status" in
  absent)
    # Absent is NOT unproven: the address is known and is kept (an unproven
    # row has no address at all). The window is skipped, because attaching it
    # would start an agent that dies on its first prompt.
    absent=$((absent + 1))
    absent_csv="${absent_csv:+$absent_csv,}$idx"
    disp=$(jq -r '.absent_reason' <<<"$w")
    cmdstr=""
    ;;
  local)
    disp="$cmd"
    cmdstr="$cmd"
    ;;
  unproven)
    # No guess here: the compile step already refused every address another
    # host claims, so the window prints WHY and stays out of the session.
    unproven=$((unproven + 1))
    disp=$(jq -r '.because' <<<"$w")
    cmdstr=""
    ;;
  ssh)
    remote_session=$(jq -r '.session // ""' <<<"$w")
    [ -n "$remote_session" ] ||
      die "window $idx ('$name') is on $host but names no remote tmux session"
    rw=$(jq -r '.remote_window // ""' <<<"$w")
    port=$(jq -r '.port // 0' <<<"$w")
    via=$(jq -r '.via // ""' <<<"$w")
    hop=$(jq -r '.ssh' <<<"$w")
    rhop=$(jq -r '.ssh_remote // ""' <<<"$w")
    # The attach itself: create-or-attach the named session, then select the
    # named window when the roster records one, so a restart lands on the lane
    # the roster means rather than on whatever tmux last showed.
    tmux_argv=(tmux new-session -A -s "$remote_session" -c "$dir" "$cmd")
    tmux_disp="tmux new-session -A -s $remote_session -c $dir '$cmd'"
    if [ -n "$rw" ]; then
      tmux_argv+=(';' select-window -t "$remote_session:$rw")
      tmux_disp="$tmux_disp \\; select-window -t $remote_session:$rw"
    fi
    # ssh sends its remote command as ONE string for the far shell to parse,
    # so the tmux argv is quoted into one argument here. Spreading it lets ssh
    # re-join the words unquoted, and the `;` tmux needs as a separator then
    # reaches the far shell as a command break (`select-window: command not
    # found` on the vera lane).
    tmux_line=$(printf '%q ' "${tmux_argv[@]}")
    tmux_line=${tmux_line% }
    pflag=""
    [ "$port" = "0" ] || pflag=" -p $port"
    if [ -n "$via" ]; then
      via_port=$(jq -r '.via_port // 0' <<<"$w")
      vflag=""
      [ "$via_port" = "0" ] || vflag=" -p $via_port"
      inner=(ssh -t${pflag} "$rhop" "$tmux_line")
      innerstr=$(printf '%q ' "${inner[@]}")
      innerstr=${innerstr% }
      ssh_argv=(ssh -t${vflag} "$hop" "$innerstr")
      disp="ssh -t$vflag $hop \"ssh -t$pflag $rhop $tmux_disp\""
    else
      ssh_argv=(ssh -t${pflag} "$hop" "$tmux_line")
      disp="ssh -t$pflag $hop $tmux_disp"
    fi
    cmdstr=$(printf '%q ' "${ssh_argv[@]}")
    cmdstr=${cmdstr% }
    ;;
  *)
    die "window $idx ('$name') has unknown compiled status '$status'"
    ;;
  esac
  plan+=("$idx|$name|$host|$dir|$status|$target|$disp|$cmdstr")
done

printf 'session  %s on %s\n' "$session" "$roster_host"
printf 'workdir  %s\n' "$(jq -r '.workdir // ""' <<<"$roster")"
printf '\n%-2s %-15s %-7s %s\n' "#" "WINDOW" "HOST" "TARGET"
for p in "${plan[@]}"; do
  IFS='|' read -r idx name host dir status target disp _ <<<"$p"
  printf '%-2s %-15s %-7s %s\n' "$idx" "$name" "${host:-—}" "$target"
  case "$status" in
    absent)
      printf '%-27s ABSENT: %s\n' "" "$disp"
      printf '%-27s metered: %s\n' "" "$(jq -r '.metered // ""' <<<"$(jq -c --argjson i "$idx" '.windows[] | select(.window == $i)' <<<"$roster")")"
      printf '%-27s apply will not attach this lane; its address and jump stay recorded (clear `absent` to resume)\n' ""
      ;;
    unproven) printf '%-27s UNPROVEN: %s\n' "" "$disp" ;;
    *) printf '%-27s %s  (cwd %s)\n' "" "$disp" "$dir" ;;
  esac
done
printf '\n'

if [ "$absent" != 0 ]; then
  printf 'plan: %s of %s declared window(s) absent — apply skips them and the other %s stay unchanged\n' \
    "$absent" "${#plan[@]}" "$(( ${#plan[@]} - absent ))"
fi

if [ "$unproven" != 0 ]; then
  if [ "$mode" = apply ]; then
    printf 'panes-rebuild: %s window(s) have no address that identifies exactly one host; refusing to guess\n' "$unproven" >&2
    exit 5
  fi
  printf 'apply would refuse: %s window(s) are unproven (no unique address)\n' "$unproven"
fi

if tmux has-session -t "=$session" 2>/dev/null; then
  printf 'existing %s: %s\n' "$session" \
    "$(tmux list-windows -t "=$session" -F '#{window_index}:#{window_name}' 2>/dev/null | paste -sd' ' -)"
  # The numbering hole is deliberate, so plan names it rather than leaving a
  # reader to wonder why 3 is missing — and a hole no absent row explains is
  # reported as drift instead of passing as intentional.
  live_csv=$(tmux list-windows -t "=$session" -F '#{window_index}' 2>/dev/null | sort -n | paste -sd, -)
  printf 'numbering roster %s | live %s\n' "$declared_csv" "${live_csv:-none}"
  missing_csv=$(comm -23 <(tr ',' '\n' <<<"$declared_csv" | sort -n) <(tr ',' '\n' <<<"$live_csv" | grep . | sort -n) 2>/dev/null | paste -sd, -)
  if [ -n "$missing_csv" ]; then
    if [ "$missing_csv" = "$absent_csv" ]; then
      printf 'hole %s explained: the roster declares it absent, and the index is kept so a resume reattaches the same window\n' "$missing_csv"
    else
      printf 'hole %s is not explained: no absent row names it — reconcile the roster and the session\n' "$missing_csv"
    fi
  fi
  if [ "$mode" = plan ]; then
    # A plan is informational: it prints both refusals and still succeeds.
    printf 'apply would refuse: the session is alive (RECREATE=1 kills and rebuilds it)\n'
  else
    if [ "${RECREATE:-0}" != "1" ]; then
      printf 'panes-rebuild: %s is already alive; pass RECREATE=1 to kill it and rebuild (destructive)\n' "$session" >&2
      exit 3
    fi
    tmux kill-session -t "=$session"
    printf 'killed %s\n' "$session"
  fi
fi

if [ "$mode" = plan ]; then
  printf 'plan only — no session created. APPLY=1 creates it.\n'
  exit 0
fi

# Identity, before the session: an address is only trusted once the box behind
# it answers with the hostname the roster recorded, so a shared endpoint that
# flips hosts fails here instead of producing a session on the wrong machine.
# A jump window is probed through its jump, because the alias resolves there.
probe_remote() {
  local winj=$1
  shift
  local hop rport rvia rvia_port rinner
  hop=$(jq -r '.ssh' <<<"$winj")
  rport=$(jq -r '.port // 0' <<<"$winj")
  rvia=$(jq -r '.via // ""' <<<"$winj")
  rvia_port=$(jq -r '.via_port // 0' <<<"$winj")
  local base=(ssh -t -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8)
  if [ -z "$rvia" ]; then
    [ "$rport" = "0" ] || base+=(-p "$rport")
    "${base[@]}" "$hop" "$@"
    return
  fi
  local inner=(ssh -t -o BatchMode=yes -o ConnectTimeout=8)
  [ "$rport" = "0" ] || inner+=(-p "$rport")
  inner+=("$(jq -r '.ssh_remote' <<<"$winj")" "$@")
  rinner=$(printf '%q ' "${inner[@]}")
  rinner=${rinner% }
  [ "$rvia_port" = "0" ] || base+=(-p "$rvia_port")
  "${base[@]}" "$hop" "$rinner"
}
for p in "${plan[@]}"; do
  IFS='|' read -r idx name host _dir status _target _disp _cmdstr <<<"$p"
  [ "$status" = ssh ] || continue
  win=$(jq -c --argjson i "$idx" '.windows[] | select(.window == $i)' <<<"$roster")
  seen=$(probe_remote "$win" hostname 2>/dev/null) || seen=""
  # The identity is the host row's own `hostname`, not the roster key: `vera`
  # answers `vera-elven-goddess`, and a key compared as a hostname refuses a
  # lane that is in fact the right box.
  want=$(jq -r '.hostname // .host' <<<"$win")
  if [ "$seen" != "$want" ]; then
    printf 'panes-rebuild: window %s target answers hostname=%s, inventory says %s; refusing to attach\n' \
      "$idx" "${seen:-nothing}" "$want" >&2
    exit 6
  fi
  printf 'identity %s:%s answers hostname=%s\n' "$session" "$idx" "$seen"
done

# tmux runs a window command through the user's DEFAULT shell, which is nushell
# here — and a %q-quoted `sh -c` line is a parse error to it. So each plan
# command goes into a launcher under the state dir and the window runs that
# path: /bin/sh reads the quoting, whatever shell owns the pane.
launcher_dir="${XDG_STATE_HOME:-$HOME/.local/state}/agent-panes"
mkdir -p "$launcher_dir"
first=1
for p in "${plan[@]}"; do
  IFS='|' read -r idx name host dir transport target _disp cmdstr <<<"$p"
  if [ "$transport" = absent ]; then
    printf 'skipped %s:%s (%s, %s → %s) — absent, so nothing was created\n' \
      "$session" "$idx" "$name" "$host" "$target"
    continue
  fi
  safe_name=${name//[^A-Za-z0-9_.-]/-}
  launcher="$launcher_dir/$session-$idx-$safe_name.sh"
  {
    printf '#!/bin/sh\n'
    printf '# generated by task agents:panes:rebuild — edit the roster, not this file\n'
    printf 'export GH_PAGER=cat\n'
    printf 'export AGENT_SESSION=%s\n' "$safe_name"
    printf 'exec %s\n' "$cmdstr"
  } >"$launcher"
  chmod 700 "$launcher"
  if [ "$first" = 1 ]; then
    tmux new-session -d -s "$session" -n "$name" -c "$dir" "$launcher"
    # Session level too, so a window opened later in this session (a respawned
    # pane, `tmux new-window`) is marked as well. The pane's own lane still wins:
    # the launcher exports it.
    tmux set-environment -t "=$session" AGENT_SESSION "$session"
    first=0
  else
    tmux new-window -d -t "$session:$idx" -n "$name" -c "$dir" "$launcher"
  fi
  printf 'created %s:%s (%s, %s → %s)\n' "$session" "$idx" "$name" "$host" "$target"
done

# A crashed or exited pane must stay visible for pane-watch's death receipt
# instead of vanishing with its scrollback, so the option belongs to the session
# creation path rather than to an operator's interactive tmux session.
tmux set-option -t "=$session" remain-on-exit on 2>/dev/null ||
  printf 'panes-rebuild: could not set remain-on-exit on %s; pane-watch receipts may miss a vanished pane\n' "$session" >&2

# The verdict half. pane-watch is the judge of a pane, not a window list, and it
# already knows the idle and busy shapes of these TUIs.
state_of() {
  # pane-watch prints `STATE: target`; the verdict below compares bare STATE,
  # so strip the colon that names the field.
  awk -v t="$1" '$2 == t {sub(/:$/, "", $1); print $1; exit}' <<<"$watch_out"
}
watch_out=""
deadline=$(( $(date +%s) + ${VERIFY_S:-20} ))
while :; do
  watch_out=$(bash scripts/task/pane-watch.sh 2>/dev/null || true)
  dead=0
  for p in "${plan[@]}"; do
    IFS='|' read -r idx _name _host _dir status _target _disp _cmdstr <<<"$p"
    if [ "$status" = absent ]; then continue; fi
    case "$(state_of "$session:$idx.1")" in
      BUSY | IDLE) ;;
      *) dead=$((dead + 1)) ;;
    esac
  done
  [ "$dead" = 0 ] && break
  [ "$(date +%s)" -lt "$deadline" ] || break
  sleep 2
done

printf '\n%-2s %-14s %s\n' "#" "WINDOW" "PANE"
failed=0
for p in "${plan[@]}"; do
  IFS='|' read -r idx name _host _dir status _target _disp _cmdstr <<<"$p"
  if [ "$status" = absent ]; then
    printf '%-2s %-14s ABSENT — not attached, by design\n' "$idx" "$name"
    continue
  fi
  s=$(state_of "$session:$idx.1")
  case "$s" in
    BUSY) verdict="BUSY — trusted" ;;
    IDLE) verdict="IDLE — alive, no turn running (not trusted until its work starts)" ;;
    RELEASED)
      verdict="RELEASED — session parked on a model picker, not ready to work"
      failed=$((failed + 1))
      ;;
    MODAL)
      verdict="MODAL — parked on an operator decision, not ready to work"
      failed=$((failed + 1))
      ;;
    *)
      verdict="DEAD — no agent TUI in the pane"
      failed=$((failed + 1))
      ;;
  esac
  printf '%-2s %-14s %s\n' "$idx" "$name" "$verdict"
done

if [ "$failed" != 0 ]; then
  printf 'panes-rebuild: %s pane(s) never came up; read `agents:tmux:show NAME=` before trusting the session\n' "$failed" >&2
  exit 1
fi
printf '\nsession %s rebuilt: %s pane(s) up, %s absent (skipped on purpose). Trust only BUSY.\n' \
  "$session" "$(( ${#plan[@]} - absent ))" "$absent"
