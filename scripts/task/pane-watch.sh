#!/usr/bin/env bash
# pane-watch — report which tmux panes are truly idle, busy, or unknowable.
#
# The pane-idle-watch cron reads this to decide what to drive. Windows are
# discovered, never hardcoded. An `ssh` pane is scanned too, but ONLY when its
# capture shows an agent TUI (freebuff/devin) — a raw remote shell is reported
# SKIP and never typed into. That is what makes an `ssh -t delphi ... tmux
# attach` pane driveable through the tunnel while a plain `ssh host` shell stays
# untouched. When the ssh client's own render is blank or dot-only after a pty
# resize, the capture is not evidence: the watcher resolves the remote host and
# tmux session from the ssh process or the compiled pane roster and asks that
# host's tmux server for the truth.
#
# TMUX_TMPDIR must point at the server socket dir: a cron job inherits none, and
# without it `capture-pane` finds nothing and every pane reads UNKNOWN while the
# server is alive.
#
# Ported from the fleet's `~/.hermes/scripts/pane-watch.sh`; `tests/pane-watch`
# is the regression fixture for the states and the ssh rule below.
#
# stdout: one `IDLE|BUSY|MODAL|UNKNOWN|RELEASED|SKIP: <target>` line per pane.
# RELEASED is a parked session (its model picker is where the composer was):
# alive as a process, not driveable until a model is chosen.
# MODAL is a pane parked on a question — a y/n prompt or devin's numbered
# selection — and the operator owns the answer: Enter there confirms whatever
# the caret is on, so a modal pane is reported and never typed into. The word
# is fleetpane.sh's; this watcher joins that vocabulary rather than invent one.
# PANE_WATCH_READONLY=1 turns every side effect off (receipts, xs frames, the
# RELEASED Enter) so a caller such as pane-send.sh can reuse the classifier.
# Exit: 0 always — a state report, never a failure.
set -uo pipefail

export TMUX_TMPDIR="${TMUX_TMPDIR:-/run/user/1000}"

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)

# This script reads the LOCAL tmux server, so it only tells the truth on the
# host the roster names. `[panes]` in inventory.toml is the single declaration
# (compiled to .#inventory.panes); a copy of the steward cron on another host
# reports that host's panes as absent and drives nothing. Read straight from the
# TOML so the guard costs no eval; STRICT=1 turns the warning into a stop for a
# scheduled job.
roster_host=$(awk '
  /^\[panes\]/{f=1; next} /^\[/{f=0}
  f && /^host[[:space:]]*=/{v=$3; gsub(/"/, "", v); print v; exit}' "$ROOT/inventory.toml" 2>/dev/null || true)
me=$(hostname -s 2>/dev/null || hostname)
if [ -n "$roster_host" ] && [ "$roster_host" != "$me" ]; then
  printf 'pane-watch: the roster [panes] belongs to %s, this is %s — reading the wrong tmux server\n' \
    "$roster_host" "$me" >&2
  [ "${STRICT:-0}" = "1" ] && exit 4
fi

targets=$(tmux list-windows -a -F '#{session_name}:#{window_index}.#{pane_index}|#{pane_current_command}|#{pane_pid}|#{pane_dead}' 2>/dev/null)

if [ -z "$targets" ]; then
  echo "UNKNOWN: no tmux server or no agent panes"
  exit 0
fi

. "$ROOT/scripts/task/lib/pane-redact.sh"
pane_redact_init

capture_pane() {
  # `awk NF`, not `grep -v '^$'`: freebuff's composer box draws full-width rows of
  # spaces, and those count as non-empty lines for grep — eleven of them push the
  # `working... Ns` line out of the 12-line window and a working pane reads IDLE.
  tmux capture-pane -t "$1" -p 2>/dev/null | awk 'NF' | tail -n 12 | pane_redact
}

busy_re='working\.\.\.|working\.\.|■ Esc|esc twice to interrupt|running command|running \(|Thinking ·|Running tools ·|Typing ·|Working ·|Type to steer while it works|editing files|running tools'
# The running chrome is a rendered footer row, never a bare string: the timer
# word and the marker sit on one line and the marker ends it. agents:5.1's own
# transcript quotes `■ Esc` and `esc twice to interrupt` mid-sentence (a pane
# captured a grep for them), so a substring test reads the discussion as a
# working lane even when the quote is on a tail line (2026-12-10).
running_re='(working\.\.\.|working\.\.|Thinking ·|Running tools ·|Typing ·|Working ·).*(■ Esc|esc twice to interrupt\))[[:space:]]*$|^[[:space:]]*Type to steer while it works[[:space:]]*$|·[[:space:]]●[[:space:]]Goal running|^[[:space:]]*esc to cancel([[:space:]]|$)'
# agy writes its running chrome as a footer `esc to cancel` beside the model
# line (`esc to cancel   auto · Gemini 4 Hydrogen · low`) over an ordinary `>`
# composer, with no timer: the marker is static across samples, so the busy_re
# advancing-line path ends UNKNOWN and idle_re's `^>` otherwise calls it IDLE
# (agents:3.1, 2026-12-16 03:25 on delphi: pane-watch printed IDLE while the
# pane was running greps and `task checks:appflow` under a `⣟ …` status line,
# and a steward's nudge went into a lane already mid-turn). It is a running
# footer, so it belongs in running_re where `tail -n 3` already bounds it; an
# idle agy footer carries the model line alone. The numbered modal footer says
# `esc cancel` with no `to`, so the two shapes do not collide.
# devin's goal footer is a live state, not chrome: `SWE-2.1 Medium · bypass · ● Goal
# running` sits on the footer row (the right-hand `ctrl+o to expand edits` hint follows
# it, so the phrase is not at line end) while the composer keeps drawing `❭ continue`
# rows and the `✱ Continuing goal (turn 11)` line above never moves between samples —
# so the advancing-line rule called a working lane IDLE (agents:2.1, 2026-12-13 20:55:
# a personio application mid-tool-call read IDLE in pane-watch while its footer said
# Goal running). devin writes the other states (`Goal paused|complete|cleared|blocked|
# marked`) and a transcript quoting the phrase writes `shows ● Goal running`, so the
# marker requires the footer's `· ●` pair.
idle_re='Enter a coding task|Add to the current task|for commands|Ask Devin to build|Ask Devin to|^> *$|^❭|credits left · resets'
# A released session keeps its header and model footer but offers a picker where
# the composer was: typing into it starts nothing, and reading it as IDLE is
# what would make a steward nudge a lane that cannot take a turn.
released_re='This session was released|Choose a model to start a new session|Your free session ended'
# A modal question is a parked decision, not an idle composer: devin's numbered
# maker prompt puts `❭` on option 1 and `↑↓ select · ↵ confirm` under it, so
# Enter confirms "Make repo public" instead of starting a turn (agents:4.1,
# 2026-12-07 05:45: UNKNOWN + a real selection prompt). The rest is fleetpane's
# MODAL_RE, kept in step so both read modal shapes the same way. A false positive
# costs a missed nudge; a false IDLE confirms an irreversible choice.
# The first-run splash ("Introducing Gemini Helium … esc to dismiss") is an
# onboarding banner, not a question: esc is its documented dismiss and the
# footer is the ordinary agent chrome, so it must not read MODAL. A false
# MODAL parks a finished lane on a banner that never asks anything.
modal_re='(\(|\[)[yY]/[nN](\)|\])|\(yes/no\)|do you want to (proceed|continue|allow|overwrite|delete|run)|are you sure|press (enter|any key) to (continue|exit|confirm)|(proceed|continue|overwrite|confirm)\?[[:space:]]*$|^[[:space:]]*[❯›»]?[[:space:]]*[0-9]+[.)][[:space:]]+(yes|no)|waiting for (approval|confirmation|input)|allow .* to (access|run|write)|(approve|grant).*(permission|access)\?|permission required|trust the files in this (folder|workspace)|↑↓ select · ↵ confirm|↑↓ select · ←→ 1-4 scope|↑↓ navigate.*select|↑↓ navigate[[:space:]]+enter select|↑↓ navigate[[:space:]]*•[[:space:]]*Enter[[:space:]]+select|── Private input ──|^[[:space:]]*❭[[:space:]]+[0-9]+[.)][[:space:]]|❭[[:space:]]+Allow|Bypass mode|Exec\(|Enter / Y[[:space:]]+Enable Secret Shield.*\[[nN]\][[:space:]]+Skip|│[[:space:]]+Open[[:space:]]+│'
# The project-directory picker parks on a boxed `Open` button below its
# `Recent:` list — `│  Open  │` is the chrome the tail -n 6 window still holds
# once `▍Select project directory...` scrolls off (agents:6.1, 2026-12-26). The
# │ borders are the anchor: prose quoting "Open" stays history.
# Freebuff's referral popup box sits above the composer box and footer lines
# (~11-13 rows from screen bottom on agents:6.1), past the tail -n 6 window that
# guards modal_re against scrollback quotes. Anchor to the box border + icon so
# prose quoting the phrase stays IDLE.
popup_re='│[[:space:]]*(✦ Refer friends → earn hours|⎘ Copy invite link)'
# agy (antigravity) runs a long tool as a background task: a timestamped task row
# ending in `running` and `N task(s) · /tasks` in the footer sit above a free
# composer. Static across two samples, so the two-sample rule called it IDLE and a
# steward would have typed into a working lane (agents:5.1, 2026-12-06 05:05).
live_task_re='● \[[0-9]{2}:[0-9]{2}:[0-9]{2}\].*running|[0-9]+ task\(s\)'
agent_re='Add to the current task|Enter a coding task|for commands|Ask Devin|DeepSeek|❭|working\.\.\.|working\.\.|Thinking ·|Running tools ·|Typing ·|Working ·|Type to steer while it works|for shortcuts|Gemini [0-9]|This session was released|Choose a model to start a new session|Your free session ended|[0-9]+ task\(s\)|↑↓ select|── Private input ──|Goal running|Freepi v[0-9]|Freepi - dev|Particle-1|credits left · resets'

has_busy() { grep -qiE "$busy_re" <<<"$1"; }

blank_or_dots() {
  ! grep -q '[^.[:space:]]' <<<"$1"
}

state_from_captures() {
  local out="$1" next="${2:-}" work work_next
  if grep -qiE "$released_re" <<<"$out"; then
    echo "RELEASED"
  elif grep -qE "$modal_re" <<<"$(tail -n 6 <<<"$out")" || grep -qE "$popup_re" <<<"$(tail -n 16 <<<"$out")"; then
    # a question is showing: the caret picks the answer, so this is dead to a nudge.
    # The check is scoped to the bottom of the capture: a live question's chrome
    # sits at screen bottom, while scrollback that QUOTES modal strings — agents:3.1's
    # own e58f3773 commit summary naming `esc to dismiss` / `Refer friends → earn
    # hours` / `Copy invite link` above an empty `>` composer, 2026-12-26 — is
    # history, and a whole-capture grep parked the lane MODAL and escalated it.
    echo "MODAL"
  elif grep -qE "$live_task_re" <<<"${next:-$out}"; then
    # a background task row says running right now — no advancing line needed
    echo "BUSY"
  elif grep -qiE "$running_re" <<<"$(tail -n 3 <<<"${next:-$out}")"; then
    echo "BUSY"
  elif has_busy "$out"; then
    work=$(grep -iE "$busy_re" <<<"$out" || true)
    work_next=$(grep -iE "$busy_re" <<<"$next" || true)
    if [ -n "$work_next" ] && [ "$work" != "$work_next" ]; then
      echo "BUSY"
    elif [ "$out" = "$next" ] && grep -qE "$idle_re" <<<"$next"; then
      echo "IDLE"
    elif [ -z "$work_next" ] && grep -qE "$idle_re" <<<"$next"; then
      echo "IDLE"
    else
      echo "UNKNOWN"
    fi
  elif grep -qE "$idle_re" <<<"$out"; then
    echo "IDLE"
  elif grep -qE '\? for shortcuts' <<<"$out"; then
    # agy's prompt footer: `> Auto mode: …` plus `? for shortcuts`, no marker
    # idle_re knows. No busy line above it means the composer is free.
    echo "IDLE"
  else
    echo "UNKNOWN"
  fi
}

# A dead agent TUI leaves its own scrollback — `❭ /exit`, `devin -r …` hints —
# above the shell prompt it dropped back to, so those rows are history, not a
# composer: agents:2.1 (devin on lumi, exited then at bash) read IDLE on a
# `❭ /exit` row while a nudge would have been typed into the shell. Whatever is
# on the last screen line answers, skipping blank rows and the tmux status line
# an ssh pane attached to the remote server ends on.
shell_prompt_re='[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+:[^[:space:]]*[$#]([[:space:]]|$)'
at_shell_prompt() {
  local cap="$1" line
  line=$(grep -vE '^\[.*[0-9]{2}-[A-Za-z]{3}-[0-9]{2}[[:space:]]*$' <<<"$cap" \
    | awk 'NF' | tail -n 1)
  [ -n "$line" ] || return 1
  grep -qE "$shell_prompt_re" <<<"$line"
}

ssh_descendant_args() {
  local root="${1:-}"
  [ -n "$root" ] || return 1
  ps -eo pid=,ppid=,args= 2>/dev/null | awk -v root="$root" '
    {
      pid=$1; parent=$2
      $1=""; $2=""
      sub(/^[ \t]+/, "")
      argv[pid]=$0; ppid[pid]=parent
    }
    END {
      for (pid in argv) {
        split(argv[pid], first, /[ \t]+/)
        if (first[1] != "ssh" && first[1] !~ /\/ssh$/) continue
        if (pid == root) {
          print argv[pid]
          exit
        }
        anc=ppid[pid]; depth=0
        while (anc != "" && depth++ < 32) {
          if (anc == root) {
            print argv[pid]
            exit
          }
          anc=ppid[anc]
        }
      }
    }'
}

SSH_DEST=""
SSH_PORT=""
SSH_REMOTE_SESSION=""
parse_ssh_command() {
  SSH_DEST=""
  SSH_PORT=""
  SSH_REMOTE_SESSION=""
  local line="$1" arg i dest_i
  local -a argv remote
  read -r -a argv <<<"$line"
  [ "${#argv[@]}" -gt 1 ] || return 1
  dest_i=0
  for ((i = 1; i < ${#argv[@]}; i++)); do
    arg="${argv[$i]}"
    case "$arg" in
      -p)
        i=$((i + 1))
        SSH_PORT="${argv[$i]:-}"
        ;;
      -p*) SSH_PORT="${arg#-p}" ;;
      -o|-i|-l|-F|-J|-L|-R|-D|-W|-b|-c|-m) i=$((i + 1)) ;;
      --)
        i=$((i + 1))
        if [ "$i" -lt "${#argv[@]}" ]; then
          SSH_DEST="${argv[$i]}"
          dest_i="$i"
        fi
        break
        ;;
      -*) ;;
      *)
        SSH_DEST="$arg"
        dest_i="$i"
        break
        ;;
    esac
  done
  [ -n "$SSH_DEST" ] || return 1
  remote=()
  if [ "$dest_i" -gt 0 ] && [ "$dest_i" -lt $((${#argv[@]} - 1)) ]; then
    remote=("${argv[@]:$((dest_i + 1))}")
  fi
  for ((i = 0; i < ${#remote[@]}; i++)); do
    arg="${remote[$i]}"
    arg="${arg%\"}"; arg="${arg#\"}"; arg="${arg%\'}"; arg="${arg#\'}"
    case "$arg" in
      -s)
        SSH_REMOTE_SESSION="${remote[$((i + 1))]:-}"
        ;;
      -s*) SSH_REMOTE_SESSION="${arg#-s}" ;;
      -t)
        SSH_REMOTE_SESSION="${remote[$((i + 1))]:-}"
        ;;
      -t*) SSH_REMOTE_SESSION="${arg#-t}" ;;
    esac
    SSH_REMOTE_SESSION="${SSH_REMOTE_SESSION%\"}"; SSH_REMOTE_SESSION="${SSH_REMOTE_SESSION#\"}"
    SSH_REMOTE_SESSION="${SSH_REMOTE_SESSION%\'}"; SSH_REMOTE_SESSION="${SSH_REMOTE_SESSION#\'}"
    [ -n "$SSH_REMOTE_SESSION" ] && break
  done
}

ROSTER_TRIED=0
ROSTER_JSON=""
load_roster() {
  [ "$ROSTER_TRIED" = 0 ] || return 0
  ROSTER_TRIED=1
  command -v nix >/dev/null 2>&1 || return 0
  command -v jq >/dev/null 2>&1 || return 0
  ROSTER_JSON=$(cd "$ROOT" && nix eval --json .#inventory.panes 2>/dev/null) || ROSTER_JSON=""
}

roster_entry() {
  local target="$1" session window rest
  [[ "$target" == *:* ]] || return 1
  session="${target%%:*}"
  rest="${target#*:}"
  window="${rest%%.*}"
  load_roster
  [ -n "$ROSTER_JSON" ] || return 1
  jq -c --arg session "$session" --arg window "$window" '
    (if .session == $session then .windows else [] end)
    | map(select((.window | tostring) == $window))
    | .[0] // empty
  ' <<<"$ROSTER_JSON" 2>/dev/null
}

# --- crash forensics and bounded RELEASED refresh ----------------------------
# A declared lane that dies (pane_dead=1), drops to a bare shell, or parks in
# RELEASED leaves a redacted 100-line receipt under the shared pane state dir
# and posts one concise blocked xs frame. A RELEASED pane is nudged with Enter
# only while its backoff rung is due and below the retry ceiling; MODAL and an
# exhausted RELEASED lane escalate to Hermes instead of typing into it.
DEATHS_DIR=${PANE_DEATHS_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-panes/deaths}
BACKOFF_STATE=${PANE_BACKOFF_STATE:-$HOME/.local/state/agent-panes/backoff.json}
MODAL_DIR=${PANE_MODAL_DIR:-$(dirname "$BACKOFF_STATE")/modal}
BACKOFF_SCRIPT=$ROOT/scripts/task/pane-backoff.sh
XS_POST=${PANE_WATCH_XS_POST:-$ROOT/scripts/task/xs-turn-post.sh}
HEAL_MAX=${PANE_HEAL_MAX_RETRIES:-3}

safe_lane() { printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '-' ; }

capture_receipt() {
  tmux capture-pane -p -S -100 -t "$1" 2>/dev/null | pane_redact
}

lane_for() {
  local name
  name=$(jq -r '.name // empty' <<<"$2" 2>/dev/null || true)
  [ -n "$name" ] || name=$(safe_lane "$1")
  printf '%s' "$name"
}

write_receipt() { # target lane -> path
  local target=$1 safe ts path
  safe=$(safe_lane "$2")
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  mkdir -p "$DEATHS_DIR"
  path="$DEATHS_DIR/$safe-$ts.log"
  capture_receipt "$target" >"$path"
  printf '%s' "$path"
}

post_blocked() { # lane state death_log escalate
  local lane=$1 state=$2 path=$3 escalate=$4 subj action rationale
  subj="nixconfig:pane-$(safe_lane "$lane")"
  if [ "$escalate" = 1 ]; then
    action="pane $lane state $state; death-log ${path:-none}; escalate to Hermes"
    rationale="escalate to Hermes: lane $lane is $state"
  else
    action="pane $lane state $state; death-log ${path:-none}"
    rationale="pane-watch observed $lane in state $state"
  fi
  [ -f "$XS_POST" ] || return 0
  SUBJECT="$subj" ACTION="$action" RATIONALE="$rationale" \
    OUTCOME="blocked: $lane $state" SOURCE="tmux-pane-steward" \
    timeout -k 2 8 bash "$XS_POST" >/dev/null 2>&1 || true
}

signal_dead_lane() { # target entry state
  local entry=$2 lane receipt
  [ "${PANE_WATCH_READONLY:-0}" = 1 ] && return 0
  lane=$(lane_for "$1" "$entry")
  receipt=$(write_receipt "$1" "$lane")
  post_blocked "$lane" "$3" "$receipt" 0
}

heal_released() { # target; exit 2 = retry ceiling reached, escalate
  local target=$1 base lvl out next
  [ -f "$BACKOFF_SCRIPT" ] || return 0
  base=${target%%.*}
  bash "$BACKOFF_SCRIPT" due "$target" >/dev/null 2>&1 || return 0
  lvl=$(jq -r --arg p "$base" '.[$p].level // 0' "$BACKOFF_STATE" 2>/dev/null || printf 0)
  case $lvl in '' | *[!0-9]*) lvl=0 ;; esac
  [ "$lvl" -lt "$HEAL_MAX" ] || return 2
  tmux send-keys -t "$target" Enter 2>/dev/null || true
  out=$(bash "$BACKOFF_SCRIPT" act "$target" 2>/dev/null || true)
  next=$(sed -n 's/.*level=\([0-9][0-9]*\).*/\1/p' <<<"$out" | head -n1)
  [ -n "$next" ] || next=$((lvl + 1))
  [ "$next" -lt "$HEAL_MAX" ] || return 2
  return 0
}

handle_lane_state() { # target state; only declared lanes are acted on
  local target=$1 state=$2 entry lane receipt rc esc marker
  [ "${PANE_WATCH_READONLY:-0}" = 1 ] && return 0
  case "$state" in
    RELEASED | MODAL) ;;
    *)
      [ -d "$MODAL_DIR" ] || return 0
      ;;
  esac
  entry=$(roster_entry "$target" 2>/dev/null || true)
  [ -n "$entry" ] || return 0
  lane=$(lane_for "$target" "$entry")
  marker="$MODAL_DIR/$(safe_lane "$lane")"
  if [ "$state" != MODAL ]; then
    rm -f "$marker" 2>/dev/null || true
  fi
  case "$state" in RELEASED | MODAL) ;; *) return 0 ;; esac
  if [ "$state" = RELEASED ]; then
    receipt=$(write_receipt "$target" "$lane")
    rc=0
    heal_released "$target" || rc=$?
    esc=0
    [ "$rc" = 2 ] && esc=1
    post_blocked "$lane" RELEASED "$receipt" "$esc"
  else
    if [ ! -e "$marker" ]; then
      mkdir -p "$MODAL_DIR"
      date -u +%Y%m%dT%H%M%SZ >"$marker"
      post_blocked "$lane" MODAL "" 1
    fi
  fi
}


REMOTE_DEST=""
REMOTE_PORT=""
REMOTE_TARGET=""
resolve_remote() {
  REMOTE_DEST=""
  REMOTE_PORT=""
  REMOTE_TARGET=""
  local target="$1" ssh_args="$2" entry rssh rport rsession
  parse_ssh_command "$ssh_args" 2>/dev/null || true
  REMOTE_DEST="$SSH_DEST"
  REMOTE_PORT="$SSH_PORT"
  REMOTE_TARGET="$SSH_REMOTE_SESSION"
  if [ -z "$REMOTE_DEST" ] || [ -z "$REMOTE_TARGET" ]; then
    entry=$(roster_entry "$target" 2>/dev/null || true)
    if [ -n "$entry" ]; then
      rssh=$(jq -r '.ssh // empty' <<<"$entry" 2>/dev/null)
      rport=$(jq -r '.port // 0' <<<"$entry" 2>/dev/null)
      rsession=$(jq -r '.session // empty' <<<"$entry" 2>/dev/null)
      [ -n "$REMOTE_DEST" ] || REMOTE_DEST="$rssh"
      [ -n "$REMOTE_PORT" ] || REMOTE_PORT="$rport"
      [ -n "$REMOTE_TARGET" ] || REMOTE_TARGET="$rsession"
    fi
  fi
  [ -n "$REMOTE_DEST" ] && [ -n "$REMOTE_TARGET" ]
}

remote_capture() {
  local dest="$1" port="$2" rtarget="$3" qtarget raw rc
  local -a ssh_argv
  qtarget=$(printf '%q' "$rtarget")
  ssh_argv=(ssh -o BatchMode=yes -o ConnectTimeout=4)
  if [ -n "$port" ] && [ "$port" != 0 ]; then
    ssh_argv+=(-p "$port")
  fi
  ssh_argv+=("$dest" "tmux capture-pane -t $qtarget -p 2>/dev/null || TMUX_TMPDIR=/run/user/\$(id -u) tmux capture-pane -t $qtarget -p 2>/dev/null")
  # ConnectTimeout bounds only the handshake: a host that answers and then
  # pends — tailscale's ACL check prompt is the measured case, a pane-idle-watch
  # run held 33 min on 2026-12-03 — passes connect fine and then never returns.
  # The wall clock is the only bound that covers a post-handshake pend.
  raw=$(timeout -k 2 8 "${ssh_argv[@]}" 2>/dev/null)
  rc=$?
  [ "$rc" = 0 ] || return "$rc"
  printf '%s\n' "$raw" | awk 'NF' | tail -n 12 | pane_redact
}

remote_state() {
  local target="$1" ssh_args="$2" out next state rrc
  resolve_remote "$target" "$ssh_args" || { echo "UNKNOWN"; return; }
  out=$(remote_capture "$REMOTE_DEST" "$REMOTE_PORT" "$REMOTE_TARGET")
  rrc=$?
  [ "$rrc" = 0 ] || { echo "UNKNOWN"; return; }
  next=""
  if has_busy "$out"; then
    sleep 2
    next=$(remote_capture "$REMOTE_DEST" "$REMOTE_PORT" "$REMOTE_TARGET")
    rrc=$?
    [ "$rrc" = 0 ] || { echo "UNKNOWN"; return; }
  fi
  state=$(state_from_captures "$out" "$next")
  if [ "$state" = UNKNOWN ] && ! grep -qiE "$agent_re" <<<"$out"$'\n'"$next"; then
    echo "SKIP"
  else
    echo "$state"
  fi
}

while IFS='|' read -r p cmd pid dead; do
  [ -n "$p" ] || continue
  if [ "${dead:-0}" = 1 ]; then
    entry=$(roster_entry "$p" 2>/dev/null || true)
    [ -n "$entry" ] && signal_dead_lane "$p" "$entry" DEAD
    echo "DEAD: $p"
    continue
  fi
  out=$(capture_pane "$p")
  ssh_args=""
  is_ssh=0
  if [ "$cmd" = "ssh" ]; then
    is_ssh=1
  fi
  if blank_or_dots "$out"; then
    ssh_args=$(ssh_descendant_args "${pid:-}" 2>/dev/null || true)
    [ -n "$ssh_args" ] && is_ssh=1
    if [ "$is_ssh" = 1 ]; then
      state=$(remote_state "$p" "$ssh_args")
      if [ "$state" = "SKIP" ]; then
        entry=$(roster_entry "$p" 2>/dev/null || true)
        if [ -n "$entry" ]; then
          signal_dead_lane "$p" "$entry" SHELL
          echo "DEAD: $p"
        else
          echo "SKIP: $p (remote shell, not driven)"
        fi
      else
        handle_lane_state "$p" "$state"
        echo "$state: $p"
      fi
      continue
    fi
  fi
  # A shell prompt on the last screen line means no agent is attached, whatever
  # a dead TUI's scrollback above it still says.
  if at_shell_prompt "$out"; then
    entry=$(roster_entry "$p" 2>/dev/null || true)
    if [ -n "$entry" ]; then
      signal_dead_lane "$p" "$entry" SHELL
      echo "DEAD: $p"
    elif [ "$is_ssh" = 1 ]; then
      echo "SKIP: $p (remote shell, not driven)"
    else
      echo "UNKNOWN: $p"
    fi
    continue
  fi
  # ssh pane: drive only when the capture shows an agent TUI. A raw remote shell
  # has none of these markers and is never typed into. free-pi's markers sit in
  # its footer (`🔥 Particle-1 · free … credits`) and header (`›π Freepi v…`):
  # v0.6.35 dropped the old `free-pi - dev` footer text, and capture_pane keeps
  # only the last 12 non-empty lines, so the footer lane is what a modal screen
  # still shows (measured 2026-12-14 17:50 on delphi, 0:5.1, free-pi attached
  # and parked on its drive prompt, read SKIP before these markers existed).
  if [ "$is_ssh" = 1 ]; then
    if ! grep -qiE "Add to the current task|Enter a coding task|for commands|Ask Devin|DeepSeek|❭|Freepi v[0-9]|Freepi - dev|Particle-1|credits left · resets|$released_re" <<<"$out"; then
      entry=$(roster_entry "$p" 2>/dev/null || true)
      if [ -n "$entry" ]; then
        signal_dead_lane "$p" "$entry" SHELL
        echo "DEAD: $p"
      else
        echo "SKIP: $p (remote shell, not driven)"
      fi
      continue
    fi
  fi
  # Match active TUI working/thinking indicators only — avoid raw Braille chars
  # like ⠿/⢿ that appear in Devin's static ASCII header logo.
  next=""
  if has_busy "$out"; then
    sleep 2
    next=$(capture_pane "$p")
  fi
  state=$(state_from_captures "$out" "$next")
  handle_lane_state "$p" "$state"
  echo "$state: $p"
done <<<"$targets"
