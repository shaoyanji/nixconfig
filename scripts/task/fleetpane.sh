#!/usr/bin/env bash
# fleetpane — the fleet's agent panes on one screen, declared and observed.
#
# The frame is the roster; the truth is the probe. Neither alone was enough:
#
#   * .#inventory.panes — the compiled [panes] roster: window, name, agent and
#     host per pane. It is the declaration, so a window the roster does not
#     name is not a fleet pane and is never printed. A window the roster marks
#     `absent` is ABSENT with its recorded reason, and a roster window the
#     probe does not observe is MISSING — declared, not open, which is not the
#     same as idle. (This half is the roster vocabulary, kept.)
#
#   * the probe — one parallel call per roster host carrying a single payload
#     (adopt@57e96904): tmux list-panes plus a bounded tail per pane plus the
#     checkout verdict, read-only by construction — it never sends keys, never
#     restarts anything and never writes on a host. The only local write is a
#     tail-hash cache under $XDG_CACHE_HOME/fleetpane, which is what
#     "unchanged for N minutes" means across invocations. A host the probe
#     cannot read keeps the roster word UNREAD, now with the refusal in
#     machine words (refused:pubkey, refused:tsp-ssh, unreachable:timeout)
#     instead of silence. The classifier reads the tail: MODAL beats
#     everything (a prompt that waits forever can still burn CPU), then
#     STALL on rate/quota shapes or a tail unchanged past the threshold,
#     BUSY on the working vocabulary shared with pane-watch.sh, and a pane
#     whose deepest process is a bare shell reads SHELL, never IDLE — nothing
#     is running there.
#
#   * the xs log — the live claim a pane's AGENT holds and the newest turn it
#     posted (the join is the agent name, never the window name), plus the
#     live table: every open claim fleet-wide with its age, and stale when it
#     outlives the threshold. An agent with no live claim reads `-`: silence
#     is not a closed claim and not a verdict.
#
# Every pane tail passes redact() before it can reach stdout, because a tail
# gets pasted into a ledger.
#
# Output is TOON by default because the reader is an agent; FORMAT=text is for
# a person, FORMAT=json is the whole model, FORMAT=ledger is one pasteable
# line. One block per fleet host, in roster window order, and each host block
# carries its own state counts.
#
# Usage: fleetpane.sh [--ledger] [--local-only] [--timeout S] [--quiet-min MIN]
# Env: FORMAT=toon|json|text|ledger (default toon; --ledger overrides)
#      LIMIT= the xs page, 1-200 (default 200)
#      XS_TURNS_URL= the shim (default the tailnet name)
#      AGENT_TURNS_TOKEN= overrides the sops token
#      FLEETPANE_SSH= ssh replacement (fixture)
#      FLEETPANE_LOCAL_PROBE=0 skips even the local probe (states read UNREAD)
#
# Exit: 0 the whole report was read · 3 the roster is unreadable, so there is
#       no pane to report · 4 the ledger is unreadable, so the report prints
#       without claims · 2 bad input. A pane that is UNKNOWN, UNREAD, ABSENT,
#       MISSING, MODAL or STALL is a reported state, never a failure.
set -uo pipefail

root=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
format=${FORMAT:-toon}
limit=${LIMIT:-200}
turns_url=${XS_TURNS_URL:-https://delphi.cloudforest-kardashev.ts.net:8449}
ssh_cmd=${FLEETPANE_SSH:-ssh}
local_probe=${FLEETPANE_LOCAL_PROBE:-1}
timeout_s=6
quiet_min=15
tail_n=8
stale_min=45

while [ $# -gt 0 ]; do
  case $1 in
    --ledger) format=ledger; shift ;;
    --local-only) remote_off=1; shift ;;
    --timeout) timeout_s=${2:-6}; shift 2 ;;
    --quiet-min) quiet_min=${2:-15}; shift 2 ;;
    --tail) tail_n=${2:-8}; shift 2 ;;
    *) printf 'fleetpane: unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done

die() {
  printf 'fleetpane: %s\n' "$*" >&2
  exit 2
}

case $format in
toon | json | text | ledger) ;;
*) die "FORMAT must be toon, json, text or ledger: $format" ;;
esac
case $limit in
'' | *[!0-9]*) die "LIMIT must be a number 1-200: $limit" ;;
esac
[ "$limit" -ge 1 ] && [ "$limit" -le 200 ] || die "LIMIT must be between 1 and 200: $limit"
quiet_s=${FLEETPANE_QUIET_S:-$((quiet_min * 60))}

command -v jq >/dev/null || die "jq is not on PATH"
[ "$format" != toon ] || command -v toon >/dev/null ||
  die "toon is not on PATH; use FORMAT=json or FORMAT=text"

now=$(date +%s)

roster=$(cd "$root" && nix eval --json .#inventory.panes 2>/dev/null)
case $roster in
'{'*) ;;
*)
  printf 'fleetpane: cannot read .#inventory.panes (the flake eval failed; run `nix eval --json .#inventory.panes` to see why)\n' >&2
  exit 3
  ;;
esac

# --- redact: applied to every pane tail line before it can reach stdout ------
# A tail is pasted into ledgers, so it must be safe by construction.
redact() {
  sed -E \
    -e 's/((authorization|bearer|token|secret|passw(or)?d|api[_-]?key|apikey|credential)[[:space:]]*[=:][[:space:]]*)[^[:space:]"'"'"']+/\1<redacted>/Ig' \
    -e 's/(sk|pk|rk)-[A-Za-z0-9_-]{12,}/<redacted-key>/g' \
    -e 's/gh[pousr]_[A-Za-z0-9]{20,}/<redacted-gh>/g' \
    -e 's/github_pat_[A-Za-z0-9_]{20,}/<redacted-gh>/g' \
    -e 's/xox[abprs]-[A-Za-z0-9-]{10,}/<redacted-slack>/g' \
    -e 's/AKIA[0-9A-Z]{16}/<redacted-aws>/g' \
    -e 's/eyJ[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/<redacted-jwt>/g' \
    -e 's/-----BEGIN [A-Z ]*PRIVATE KEY-----/<redacted-private-key>/g' \
    -e 's/\b[0-9a-f]{40,}\b/<redacted-hex>/g' \
    -e 's/\b[A-Za-z0-9+\/]{44,}={0,2}\b/<redacted-b64>/g' \
  | cut -c1-160
}

# --- the probe body: ONE process per host, one payload back ------------------
# Runs as: ssh <host> bash -s -- <tail_n>  or  bash -s locally.
# Emits \x1f-separated records: H host · N note · P pane · T tail.
# Read-only by construction: list-panes, capture-pane and /proc are reads.
probe_body() { cat <<'PROBE'
set -u
tail_n=${1:-8}
now=$(date +%s 2>/dev/null || echo 0)
printf 'H\037%s\037%s\n' "$(hostname -s 2>/dev/null || echo '?')" "$now"
if ! command -v tmux >/dev/null 2>&1; then
  printf 'N\037no-tmux\n'; exit 0
fi
lines=$(tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}	#{window_name}	#{pane_title}	#{pane_current_command}	#{pane_pid}	#{window_activity}	#{pane_in_mode}	#{alternate_on}	#{pane_dead}	#{pane_active}' 2>/dev/null) || { printf 'N\037no-server\n'; exit 0; }
[ -n "$lines" ] || { printf 'N\037no-server\n'; exit 0; }
# two CPU samples 0.6s apart: a one-shot snapshot cannot tell busy from quiet
sample() {
  printf '%s\n' "$lines" | while IFS='	' read -r lane rest; do
    pid=$(printf '%s\n' "$lines" | awk -F'	' -v l="$lane" '$1==l{print $5; exit}')
    child=$(pgrep -P "$pid" 2>/dev/null | head -1)
    [ -n "${child:-}" ] || child=$pid
    t=0
    [ -r "/proc/$child/stat" ] && t=$(awk '{print $14+$15}' "/proc/$child/stat" 2>/dev/null)
    printf '%s\t%s\n' "$lane" "${t:-0}"
  done
}
s0=$(sample); sleep 0.6; s1=$(sample)
printf '%s\n' "$lines" | while IFS='	' read -r lane wname title cmd pid act mode alt dead active; do
  [ -n "$lane" ] || continue
  t0=$(printf '%s\n' "$s0" | awk -F'	' -v l="$lane" '$1==l{print $2; exit}')
  t1=$(printf '%s\n' "$s1" | awk -F'	' -v l="$lane" '$1==l{print $2; exit}')
  [ -n "${t1:-}" ] || t1=$t0
  d=$(( ${t1:-0} - ${t0:-0} ))
  cpu=$(awk -v d="$d" 'BEGIN{printf "%.1f", (d/100.0)/0.6*100}')
  quiet=""
  case $act in ''|*[!0-9]*) : ;; *) quiet=$(( now - act )) ;; esac
  # deepest descendant is the real workload (bash -> npm -> node), so the
  # steward sees the agent, not the shell that launched it
  c=$pid
  for _ in 1 2 3 4; do
    n=$(pgrep -P "$c" 2>/dev/null | head -1)
    [ -n "${n:-}" ] || break
    c=$n
  done
  proc=$(cat "/proc/$c/comm" 2>/dev/null || echo -)
  printf 'P\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
    "$lane" "$wname" "$title" "$cmd" "${cpu:--}" "${alt:-0}" "${mode:-0}" "${dead:-0}" "${quiet:--}" "$proc"
  tmux capture-pane -p -S "-$tail_n" -t "$lane" 2>/dev/null |
    sed '/^[[:space:]]*$/d' | tail -n "$tail_n" |
    while IFS= read -r t; do printf 'T\037%s\037%s\n' "$lane" "$t"; done
done
PROBE
}

# Transport: local (exec) or ssh. Fills $PROBE_OUT or sets $PROBE_ERR to a
# machine word. Never hangs: every call is bounded by `timeout`. The margin
# over ConnectTimeout is generous because the probe's many short-lived
# processes stretch on a busy host, and a busy host is the norm for a steward:
# measured 0.09 s idle, 14 s under a parallel gate on the 2-core builder, so
# the 12 s adoption margin flapped UNREAD exactly when the fleet was working.
probe_host() {
  local host=$1 mode=$2 out rc
  PROBE_OUT=; PROBE_ERR=
  if [ "$mode" = local ]; then
    out=$(probe_body | timeout $((timeout_s + 30)) bash -s -- "$tail_n" 2>/dev/null); rc=$?
  else
    out=$(probe_body |
      timeout $((timeout_s + 30)) "$ssh_cmd" -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
        -o ConnectTimeout="$timeout_s" -o ServerAliveInterval=2 -o ServerAliveCountMax=2 \
        -o PreferredAuthentications=publickey -o PasswordAuthentication=no \
        "$host" "bash -s -- $tail_n" 2>&1); rc=$?
  fi
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then PROBE_ERR=unreachable:timeout; return 1; fi
  if [ $rc -ne 0 ]; then
    case $out in
      *'tailnet policy does not permit'*) PROBE_ERR=refused:tsp-ssh ;;
      *'Permission denied'*) PROBE_ERR=refused:pubkey ;;
      *'Host key verification failed'*) PROBE_ERR=refused:hostkey ;;
      *'Could not resolve hostname'*|*'Name or service not known'*) PROBE_ERR=unreachable:dns ;;
      *'timed out'*|*'No route to host'*|*'Connection refused'*) PROBE_ERR=unreachable:timeout ;;
      *) PROBE_ERR="refused:rc$rc" ;;
    esac
    return 1
  fi
  case $out in
    # command substitution eats the final newline, and `while read` drops a
    # last line without one — so the payload is re-terminated here.
    *$'\037'*) PROBE_OUT=${out%$'\n'}$'\n' ;;
    '') PROBE_ERR=refused:empty ;;
    *) PROBE_ERR="refused:rc$rc" ;;
  esac
  [ -n "$PROBE_OUT" ]
}

# --- classification vocabulary -----------------------------------------------
# strict modal shapes: a false positive here sends a human to a pane that
# needs nothing, so only unambiguous prompt text counts.
MODAL_RE='(\(|\[)[yY]/[nN](\)|\])|\(yes/no\)|do you want to (proceed|continue|allow|overwrite|delete|run)|are you sure|press (enter|any key) to (continue|exit|confirm)|(proceed|continue|overwrite|confirm)\?[[:space:]]*$|^[[:space:]]*[❯›»]?[[:space:]]*[0-9]+[.)][[:space:]]+(yes|no)|waiting for (approval|confirmation|input)|allow .* to (access|run|write)|(approve|grant).*(permission|access)\?|permission required|trust the files in this (folder|workspace)'
# `Working · 44s` is free-pi's live timer and was the marker whose absence made
# a working pane read UNKNOWN. The vocabulary is shared with pane-watch.sh.
BUSY_RE='esc to interrupt|ctrl\+c to (cancel|interrupt)|press esc to stop|Working ·|Working…|Working\.\.\.|Thinking ·|Running tools ·|Typing ·|editing files'
ERR_RE='Traceback \(most recent|^panic:|^FATAL|fatal error|command not found|No such file or directory'
LIMIT_RE='rate limit|429 Too Many|quota|insufficient (credit|balance)|NEED_AUTH|reconnect|retrying in|context (limit|window)'

STATE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/fleetpane
STATE=$STATE_DIR/panes.tsv

state_get() { # key -> "hash<TAB>changed<TAB>seen"
  [ -r "$STATE" ] || return 0
  awk -F'\t' -v k="$1" '$1==k{print $2"\t"$3"\t"$4; exit}' "$STATE" 2>/dev/null
}

# --- probe every roster host in parallel --------------------------------------
tmpd=$(mktemp -d "${TMPDIR:-/tmp}/fleetpane.XXXXXX") || die "no temp dir"
trap 'rm -rf "$tmpd"' EXIT
: >"$tmpd/hosts"; : >"$tmpd/panes"; : >"$tmpd/notes"

# The roster's host set, in first-appearance order.
mapfile -t roster_hosts < <(printf '%s' "$roster" | jq -r '
  [.windows[].host] | reduce .[] as $h ([]; if any(.[]; . == $h) then . else . + [$h] end) | .[]')
here=$(printf '%s' "$roster" | jq -r '.host // ""')

probe_one() { # host mode — appends payload file + host verdict row
  local h=$1 mode=$2
  if probe_host "$h" "$mode"; then
    printf '%s' "$PROBE_OUT" >"$tmpd/h.$h.out"
    printf '%s\037ok\n' "$h" >>"$tmpd/hosts.$h"
  else
    printf '%s\037%s\n' "$h" "${PROBE_ERR:-refused:unknown}" >>"$tmpd/hosts.$h"
  fi
}

pids=()
for h in "${roster_hosts[@]}"; do
  [ -n "$h" ] || continue
  if [ "$h" = "$here" ]; then
    [ "$local_probe" = 1 ] && probe_one "$h" local &
  else
    [ "${remote_off:-0}" = 1 ] || probe_one "$h" remote &
  fi
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" 2>/dev/null; done
cat "$tmpd"/hosts.* 2>/dev/null >"$tmpd/hosts" || true

# --- parse payloads into observed pane rows -----------------------------------
mkdir -p "$STATE_DIR" 2>/dev/null || true
: >"$tmpd/state.new"

emit_pane() { # <host> <tab-row> <tailtext>
  local host=$1 row=$2 tailtext=$3
  local lane wname title cmd cpu alt mode dead tquiet proc
  IFS=$'\t' read -r lane wname title cmd cpu alt mode dead tquiet proc <<<"$row"
  case $cmd in bash|zsh|sh|fish) [ -n "${proc:-}" ] && [ "$proc" != - ] && cmd="$proc" ;; esac
  local text; text=$(printf '%s' "$tailtext" | sed '/^[[:space:]]*$/d')
  local hash; hash=$(printf '%s' "$text" | sha1sum | cut -c1-12)
  local key="$host|$lane"
  local prev_cur; prev_cur=$(state_get "$key")
  local changed=$now prev_hash=
  if [ -n "$prev_cur" ]; then
    local pc
    prev_hash=${prev_cur%%$'\t'*}
    pc=$(printf '%s' "$prev_cur" | awk -F'\t' '{print $2}')
    case $pc in ''|*[!0-9]*) pc=$now ;; esac
    [ "$prev_hash" = "$hash" ] && changed=$pc
  fi
  printf '%s\t%s\t%s\t%s\n' "$key" "$hash" "$changed" "$now" >>"$tmpd/state.new"

  local quiet=$(( now - changed ))
  local flag= st=IDLE
  [ "$changed" = "$now" ] && [ -z "$prev_cur" ] && st=NEW

  # modal beats every other state: a prompt that waits forever can still burn CPU
  if printf '%s\n' "$text" | grep -qiE "$MODAL_RE"; then
    st=MODAL; flag='needs input'
  elif printf '%s\n' "$text" | grep -qiE "$LIMIT_RE"; then
    st=STALL; flag='rate/quota'
  elif [ "${dead:-0}" = 1 ]; then
    st=DEAD; flag='pane dead'
  elif printf '%s\n' "$text" | grep -qiE "$BUSY_RE"; then
    st=BUSY; flag='agent working'
  elif [ "$cpu" != "-" ] && awk -v c="$cpu" 'BEGIN{exit !(c>=1.5)}'; then
    st=BUSY
  elif [ "$quiet" -ge "$quiet_s" ]; then
    st=STALL; flag="unchanged $((quiet/60))m+"
  fi
  printf '%s\n' "$text" | grep -qE "$ERR_RE" && flag=${flag:+$flag, }err
  # a bare prompt is not a stalled agent: if the deepest process is a shell,
  # IDLE/STALL both mean "nothing running here", so say SHELL instead.
  case $cmd in bash|zsh|sh|fish) case $st in IDLE|STALL|NEW) st=SHELL; flag= ;; esac ;; esac

  local tl
  tl=$(printf '%s' "$text" | tail -n 1 | redact | tr -s ' ')
  printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
    "$host" "$lane" "$wname" "$cmd" "${cpu:--}" "$st" "$quiet" "${flag:--}" "${tl:--}" "$alt" "$tquiet" >>"$tmpd/panes"
}

parse_payload() { # <host> <payload-file>
  local host=$1 file=$2 cur= tailtext=
  [ -s "$file" ] || return 0
  while IFS=$'\x1f' read -r tag f1 f2 f3 f4 f5 f6 f7 f8 f9 f10; do
    case $tag in
      N) printf '%s\037%s\n' "$host" "$f1" >>"$tmpd/notes" ;;
      P)
        [ -n "$cur" ] && emit_pane "$host" "$cur" "$tailtext"
        cur="$f1"$'\t'"$f2"$'\t'"$f3"$'\t'"$f4"$'\t'"$f5"$'\t'"$f6"$'\t'"$f7"$'\t'"$f8"$'\t'"$f9"$'\t'"$f10"
        tailtext= ;;
      T) tailtext+="$f2"$'\n' ;;
    esac
  done <"$file"
  [ -n "$cur" ] && emit_pane "$host" "$cur" "$tailtext"
}

for f in "$tmpd"/h.*.out; do
  [ -e "$f" ] || continue
  h=${f##*/h.}; h=${h%.out}
  parse_payload "$h" "$f"
done

# commit the change-cache: new rows, then rows for panes not seen this run
if [ -s "$tmpd/state.new" ]; then
  { cat "$tmpd/state.new"
    [ -r "$STATE" ] && awk -F'\t' 'NR==FNR{k[$1]=1;next} !($1 in k)' "$tmpd/state.new" "$STATE"
  } | awk -F'\t' -v cutoff=$(( now - 7*86400 )) '($4+0)>cutoff' >"$tmpd/state.merged" 2>/dev/null
  mv "$tmpd/state.merged" "$STATE" 2>/dev/null || true
fi

# The token comes from the environment when a caller already holds one, else
# from the sops plane through the one file allowed to spell its path.
token=${AGENT_TURNS_TOKEN:-}
if [ -z "$token" ]; then
  . "$root/scripts/task/lib/paths.sh"
  token=$(secret_get '["agent-turns-token"]') || token=""
fi
events='{"events":[]}'
note_exit=0
if [ -z "$token" ] || [ "${#token}" -lt 32 ]; then
  printf 'fleetpane: no agent-turns token (AGENT_TURNS_TOKEN, or the sops agent-turns-token) — the report prints without claims\n' >&2
  note_exit=4
else
  resp=$(curl -sS --max-time 15 -H "Authorization: Bearer $token" \
    "$turns_url/v1/events?limit=$limit" 2>/dev/null) || resp=""
  case $resp in
  '{'*) events=$resp ;;
  *)
    printf 'fleetpane: no answer from %s — check the MagicDNS name and that the shim is up\n' "$turns_url" >&2
    note_exit=4
    ;;
  esac
fi

# The observed rows and host verdicts as JSON for the join.
panes_json=$(jq -R -s '
  split("\n") | map(select(length > 0) | split("\u001f"))
  | map({host: .[0], lane: .[1], wname: .[2], cmd: .[3], cpu: .[4],
         state: .[5], quiet: (.[6] | tonumber? // 0), flag: .[7], tail: .[8]})' <"$tmpd/panes") || die "the observed panes did not parse; is jq intact?"
hosts_json=$(jq -R -s '
  split("\n") | map(select(length > 0) | split("\u001f"))
  | map({key: .[0], value: .[1]}) | from_entries' <"$tmpd/hosts") || hosts_json='{}'
notes_json=$(jq -R -s '
  split("\n") | map(select(length > 0) | split("\u001f"))
  | map({key: .[0], value: .[1]}) | from_entries' <"$tmpd/notes") || notes_json='{}'

# The three blobs can each outgrow a single argv entry: beyond 128 KiB one
# --argjson argument is E2BIG no matter how wide ARG_MAX is, and a 200-turn
# ledger page crosses that line on a busy day. They go to jq as files.
model_dir=$(mktemp -d)
trap 'rm -rf "$tmpd" "$model_dir"' EXIT
printf '%s' "$roster" >"$model_dir/roster.json"
printf '%s' "$panes_json" >"$model_dir/panes.json"
printf '%s' "$hosts_json" >"$model_dir/hosts.json"
printf '%s' "$notes_json" >"$model_dir/notes.json"
printf '%s' "$events" >"$model_dir/events.json"

model=$(jq -nc \
  --slurpfile roster "$model_dir/roster.json" \
  --slurpfile observed "$model_dir/panes.json" \
  --slurpfile hostv "$model_dir/hosts.json" \
  --slurpfile notes "$model_dir/notes.json" \
  --slurpfile events "$model_dir/events.json" \
  --argjson now "$now" \
  --argjson stale_s "$((stale_min * 60))" '
  def clip($n): if length > $n then .[0:$n] + "…" else . end;
  def kind: ((.outcome // "") | split(" ")[0] | split(":")[0]);
  ($roster[0]) as $roster | ($observed[0]) as $obs | ($hostv[0]) as $hostv
  | ($notes[0]) as $notes | ($events[0]) as $events
  | ($roster.session // "") as $session
  | ($events.events // []) as $ev
  | ($ev
     | reduce .[] as $e ({}; if has($e.subject // "") then . else . + {($e.subject // ""): $e} end)
     | [.[]]) as $newest
  | ($newest | map(select(kind as $k | $k == "in_progress" or $k == "blocked" or $k == "failed"))) as $open
  | ($open | sort_by(.ts // "") | reverse
     | reduce .[] as $e ({}; if has($e.source // "") then . else . + {($e.source // ""): $e} end)) as $claim
  | ($ev | sort_by(.ts // "") | reverse
     | reduce .[] as $e ({}; if has($e.source // "") then . else . + {($e.source // ""): $e} end)) as $last
  # the xs live table: every open claim with its age, stale past the threshold
  | [ ($open | sort_by(.ts) | reverse)[]
      | ((.ts | fromdateiso8601?) // $now) as $t
      | {ts: .ts, source: (.source // "-"), subject: ((.subject // "-") | clip(60)),
         outcome: (kind), age: ($now - $t),
         freshness: (if ($now - $t) > $stale_s then "stale" else "live" end)} ] as $xs_live
  | [ ($roster.windows // [])[] as $w
      | ($w.agent // "") as $agent
      | ($session + ":" + (($w.window // 0) | tostring)) as $key
      | ($w.host // "") as $h
      # the observed lane for this roster window: same host, same lane key
      | ([ $obs[] | select(.host == $h and (.lane | split(".") [0]) == $key) ] | first) as $o
      | (if ($w.absent // false) then "ABSENT"
         elif $o != null then $o.state
         elif ($w.local // false) then
           (if ($hostv[$h] // "") == "ok" then "MISSING"
            elif ($notes[$h] // "") == "no-server" or ($notes[$h] // "") == "no-tmux" then "MISSING"
            else "UNREAD" end)
         else
           (if ($hostv[$h] // "") == "ok" then "MISSING"
            elif ($notes[$h] // "") != "" then "MISSING"
            else "UNREAD" end) end) as $state
      | {host: $h,
         window: ($w.window // 0),
         name: ($w.name // ""),
         agent: $agent,
         state: $state,
         probe: ($hostv[$h] // "unprobed"),
         cpu: (if $o != null then $o.cpu else "-" end),
         quiet: (if $o != null then $o.quiet else 0 end),
         tail: (if $o != null then ($o.tail | clip(90)) else "-" end),
         claim: (if $state == "ABSENT" then "-"
                 else (($claim[$agent].subject // "-") | clip(70)) end),
         turn: (if $state == "ABSENT" then "-"
                else (($last[$agent]) as $t
                      | if $t == null then "-"
                        else (($t.ts // "")[11:16] + " " + ($t | kind)) end) end),
         note: (if $state == "ABSENT" then (($w.absent_reason // "") | clip(90))
                elif $state == "UNREAD" then
                  (if ($hostv[$h] // "unprobed") != "ok" and ($hostv[$h] // "") != ""
                   then "probe: " + ($hostv[$h] // "unprobed")
                   elif ($w.local // false) then "witness here, not observed"
                   else "probe: unprobed" end)
                elif $state == "MISSING" then "declared in the roster, not open there"
                elif $o != null and ($o.flag // "-") != "-" and ($o.flag // "") != "" then $o.flag
                else "" end)} ] as $panes
  | ([ $panes[].host ] | reduce .[] as $h ([]; if any(.[]; . == $h) then . else . + [$h] end)) as $hosts
  | {roster: ($roster.host // ""),
     xs_live: $xs_live,
     hosts: [ $hosts[] as $h
       | ($panes | map(select(.host == $h))) as $p
       | {host: $h,
          here: (($roster.host // "") == $h),
          probe: ($hostv[$h] // "unprobed"),
          busy: ([$p[] | select(.state == "BUSY")] | length),
          idle: ([$p[] | select(.state == "IDLE")] | length),
          modal: ([$p[] | select(.state == "MODAL")] | length),
          stall: ([$p[] | select(.state == "STALL")] | length),
          shell: ([$p[] | select(.state == "SHELL")] | length),
          dead: ([$p[] | select(.state == "DEAD")] | length),
          new: ([$p[] | select(.state == "NEW")] | length),
          unknown: ([$p[] | select(.state == "UNKNOWN")] | length),
          missing: ([$p[] | select(.state == "MISSING")] | length),
          unread: ([$p[] | select(.state == "UNREAD")] | length),
          absent: ([$p[] | select(.state == "ABSENT")] | length),
          panes: ($p | map({window, name, agent, state, probe, cpu, quiet, tail, claim, turn, note}))}]}
') || die "the roster or the ledger did not render; is jq intact?"

case $format in
json) printf '%s\n' "$model" | jq -S . ;;
toon) printf '%s\n' "$model" | toon -e ;;
ledger)
  printf '%s\n' "$model" | jq -r '
    def cnt($s): [.hosts[].panes[] | select(.state == $s)] | length;
    "fleetpane \(.roster) "
    + ([.hosts[] | "\(.host):\(.panes | length)"] | join(" "))
    + " busy=\(cnt("BUSY")) modal=\(cnt("MODAL")) stall=\(cnt("STALL")) shell=\(cnt("SHELL")) idle=\(cnt("IDLE")) missing=\(cnt("MISSING")) unread=\(cnt("UNREAD")) absent=\(cnt("ABSENT"))"
    + " | xs-live=\(.xs_live | length) stale=\([.xs_live[] | select(.freshness == "stale")] | length)"
    + (if ([.hosts[].panes[] | select(.state == "MODAL" or .state == "STALL" or .state == "DEAD")] | length) > 0
       then " | attention: " + ([.hosts[].panes[] | select(.state == "MODAL" or .state == "STALL" or .state == "DEAD") | "\(.host):\(.window) \(.state) \(.agent)"] | join("; "))
       else "" end)' | redact
  ;;
text)
  printf '%s\n' "$model" | jq -r '
    "roster \(.roster) · \(.hosts | length) hosts · \(([.hosts[].panes | length] | add) // 0) panes",
    (.hosts[]
      | "\(.host)\(if .here then " (here)" else "" end) — \(.panes | length) panes: \(.busy) busy, \(.idle) idle, \(.modal) modal, \(.stall) stall, \(.shell) shell, \(.missing) missing, \(.unread) unread, \(.absent) absent"),
    (.hosts[] as $h
      | $h.panes[]
      | "  \($h.host):\(.window) \(.state) \(.name) [\(.agent)] claim=\(.claim) turn=\(.turn)\(if .note != "" then " — \(.note)" else "" end)"),
    (if (.xs_live | length) > 0
     then "", "xs live:", (.xs_live[] | "  \(.ts[11:16]) \(.outcome) \(.source) \(.subject) \(.freshness)")
     else "" end)'
  ;;
esac

[ "$note_exit" = 4 ] && exit 4
exit 0
