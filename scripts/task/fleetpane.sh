#!/usr/bin/env bash
# fleetpane — the whole steward question in one read-only call.
#
# Stewarding cost four round trips per judgement: tmux state here, the xs
# ledger there, git somewhere else, then one tail per pane. This asks all of it
# once, in parallel, and degrades per host instead of hanging: panes (with the
# agent actually running, not the shell that launched it), BUSY/MODAL/STALL per
# pane, live xs claims with outcomes, checkout cleanliness and distance from
# origin, and which hosts refused us and in whose words.
#
# READ-ONLY BY CONSTRUCTION: it never sends keys to a pane, never restarts
# anything and never writes to a host. `tmux list-panes`/`capture-pane` and
# /proc are reads. The only local write is a tail-hash cache under
# $XDG_CACHE_HOME/fleetpane so "unchanged for N minutes" survives between runs;
# delete the directory to forget history. A pane line leaves through a redactor
# (bearer/token/password shapes, sk-/ghp_/xox/AKIA keys, JWTs, PEM headers, long
# hex and base64), because a tail gets pasted into a ledger.
#
# Exit: 0 nothing needs attention · 1 attention (modal, stall, blocked/failed or
# stale xs claim, dirty checkout, unreachable host) · 2 it could not run.
# A standing refusal (refused:tsp-ssh / refused:pubkey) is reported but is not
# attention: it is a property of this node's tailnet ACL, and counting it would
# pin the exit code at 1 and bury the signals that do change.
#
# Task: agents:fleetpane. Fixture: tests/fleetpane/run.sh. Design: xs stays the
# verified record (agents:xs:list); a quiet pane proves nothing on its own.
#
# Usage: fleetpane [options]
#   --hosts a,b        probe exactly these (else online linux tailnet peers)
#   --all              include offline peers (they report offline, fast)
#   --local-only       skip host probing
#   --no-health        skip the gatus fleet-health fallback
#   --repo PATH[,PATH] checkouts to report (default: auto-detected under $HOME)
#   --workdir PATHS    remote checkout candidates, `:`-separated (default:
#                      resolved repo root or FLEETPANE_WORKDIR)
#   --stale MIN        xs claim stale threshold in minutes (default 45)
#   --quiet-min MIN    pane unchanged-minutes before STALL (default 15)
#   --tail N           tail lines kept for modal detection (default 8)
#   --timeout S        per-host ssh timeout seconds (default 6)
#   --tmux-socket NAME probe a named tmux server (`tmux -L NAME`) instead of default
#   --json             machine-readable
#   --ledger           one line, ledger-pasteable
#   --no-color         plain text
#   -h|--help
#
# Env: FLEETPANE_XS_CLI  turn-log command (default `os xs`; `xs` after install)
# The xs bearer is the client's: AGENT_TURNS_TOKEN, AGENT_TURNS_TOKEN_FILE,
# ~/.config/agent-turns/token or ~/.config/fleet/env. This script never reads it.
set -uo pipefail

VERSION=1.0.0
SELF=${BASH_SOURCE[0]}
ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
STATE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/fleetpane
STATE=$STATE_DIR/panes.tsv
INV=${FLEETPANE_INVENTORY:-$ROOT/inventory.toml}
# tailscale lives on PATH on a managed host; nova/vera pin it as a GC root.
TS_BIN=${FLEETPANE_TAILSCALE:-$(command -v tailscale 2>/dev/null || echo /nix/var/nix/gcroots/tailscale-vera/bin/tailscale)}
XS_URL=${XS_TURNS_URL:-https://delphi.cloudforest-kardashev.ts.net:8449}
GATUS=${FLEETPANE_GATUS:-http://delphi:8181/api/v1/endpoints/statuses}
SSH_CMD=${FLEETPANE_SSH:-ssh}
SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new
          -o ConnectTimeout=4 -o ServerAliveInterval=2 -o ServerAliveCountMax=2
          -o PreferredAuthentications=publickey
          -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no)

want_local=1; want_remote=1; all_peers=0; want_health=1
quiet_min=15; stale_min=45; tail_n=8; to=6; tmux_socket=; quiet_s=${FLEETPANE_QUIET_S:-}
fmt=table; color=auto; explicit_hosts=; repos=
# first existing candidate wins; a directory that exists without a .git is
# reported as not-a-checkout rather than as an unanswerable distance.
workdir=${FLEETPANE_WORKDIR:-$(git -C "$(dirname -- "${BASH_SOURCE[0]}")" rev-parse --show-toplevel 2>/dev/null || (CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd))}

die() { printf 'fleetpane: %s\n' "$*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case $1 in
    --hosts) explicit_hosts=${2:-}; shift 2 ;;
    --hosts=*) explicit_hosts=${1#*=}; shift ;;
    --all) all_peers=1; shift ;;
    --local-only) want_remote=0; shift ;;
    --remote-only) want_local=0; shift ;;
    --no-health) want_health=0; shift ;;
    --repo) repos=${2:-}; shift 2 ;;
    --repo=*) repos=${1#*=}; shift ;;
    --workdir) workdir=${2:-}; shift 2 ;;
    --workdir=*) workdir=${1#*=}; shift ;;
    --stale) stale_min=${2:-45}; shift 2 ;;
    --quiet-min) quiet_min=${2:-15}; shift 2 ;;
    --tail) tail_n=${2:-8}; shift 2 ;;
    --timeout) to=${2:-6}; shift 2 ;;
    --tmux-socket) tmux_socket=${2:-}; shift 2 ;;
    --tmux-socket=*) tmux_socket=${1#*=}; shift ;;
    --json) fmt=json; shift ;;
    --ledger) fmt=ledger; shift ;;
    --no-color) color=never; shift ;;
    -h|--help) sed -n '2,40p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

case ${FLEETPANE_QUIET_S:-} in ''|*[!0-9]*) : ;; *) quiet_s=$FLEETPANE_QUIET_S ;; esac
[ -n "$quiet_s" ] || quiet_s=$((quiet_min * 60))
for v in quiet_min stale_min tail_n to; do
  case ${!v} in ''|*[!0-9]*) die "--$v wants a number, got '${!v}'" ;; esac
done

if [ "$color" = auto ]; then [ -t 1 ] && color=always || color=never; fi
if [ "$color" = always ]; then
  C_RST=$'\033[0m'; C_DIM=$'\033[2m'; C_B=$'\033[1m'
  C_RED=$'\033[31m'; C_YEL=$'\033[33m'; C_GRN=$'\033[32m'; C_CYA=$'\033[36m'
else C_RST=; C_DIM=; C_B=; C_RED=; C_YEL=; C_GRN=; C_CYA=; fi

now=$(date +%s)
stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# --- secret hygiene: applied to every pane line before it can reach stdout ----
# Anything that looks like a credential is replaced, not hidden behind a flag:
# a tail is pasted into ledgers, so it must be safe by construction.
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

# --- remote probe body: ONE process per host, one payload back -----------------
# Runs as: ssh <host> bash -s -- <tail_n> <workdir>
# Emits \x1f-separated records: H host · D distro/load · P pane · T tail · G git
probe_body() { cat <<'PROBE'
set -u
tail_n=${1:-8}; workdir=${2:-}; sock=${3:-}
tmuxc() { if [ -n "$sock" ]; then tmux -L "$sock" "$@"; else tmux "$@"; fi; }
now=$(date +%s 2>/dev/null || echo 0)
printf 'H\037%s\037%s\037%s\037%s\n' "$(hostname 2>/dev/null || echo '?')" \
  "$(printf '%.0f' "$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)" 2>/dev/null)" \
  "$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null || echo '?')" \
  "$(nproc 2>/dev/null || echo '?')"
if ! command -v tmux >/dev/null 2>&1; then
  printf 'N\037no-tmux\n'; exit 0
fi
lines=$(tmuxc list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}	#{window_name}	#{pane_title}	#{pane_current_command}	#{pane_pid}	#{window_activity}	#{pane_in_mode}	#{alternate_on}	#{pane_dead}	#{pane_active}' 2>/dev/null) || { printf 'N\037no-server\n'; exit 0; }
[ -n "$lines" ] || { printf 'N\037no-server\n'; exit 0; }
# two CPU samples 0.6s apart: a one-shot snapshot cannot tell busy from quiet
sample() {
  printf '%s\n' "$lines" | while IFS='	' read -r lane wname title cmd pid act mode alt dead active; do
    child=$(pgrep -P "$pid" 2>/dev/null | head -1)
    [ -n "${child:-}" ] || child=$pid
    t=0
    [ -r "/proc/$child/stat" ] && t=$(awk '{print $14+$15}' "/proc/$child/stat" 2>/dev/null)
    printf '%s\t%s\n' "$lane" "${t:-0}"
  done
}
s0=$(sample); sleep 0.6; s1=$(sample)
cpuof() {
  printf '%s\n' "$s0" | while IFS='	' read -r lane t0; do
    t1=$(printf '%s\n' "$s1" | awk -F'	' -v l="$lane" '$1==l{print $2; exit}')
    [ -n "${t1:-}" ] || t1=$t0
    d=$(( ${t1:-0} - ${t0:-0} ))
    # ticks (100/s) over 0.6s -> percent, one decimal
    awk -v d="$d" -v l="$lane" 'BEGIN{printf "%s %.1f\n", l, (d/100.0)/0.6*100}'
  done
}
cpus=$(cpuof)
printf '%s\n' "$lines" | while IFS='	' read -r lane wname title cmd pid act mode alt dead active; do
  [ -n "$lane" ] || continue
  cpu=$(printf '%s\n' "$cpus" | awk -F' ' -v l="$lane" '$1==l{print $2; exit}')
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
  tmuxc capture-pane -p -S "-$tail_n" -t "$lane" 2>/dev/null |
    sed '/^[[:space:]]*$/d' | tail -n "$tail_n" |
    while IFS= read -r t; do printf 'T\037%s\037%s\n' "$lane" "$t"; done
done
# The checkout verdict has three answers, and "no git here" is one of them:
# an empty distance column reads as unknown, which is what a steward must not
# be given. A candidate directory that exists without .git is not-a-checkout.
if [ -n "$workdir" ]; then
  wd=''; nogit=''
  IFS=':' read -r -a cands <<<"$workdir"
  for c in "${cands[@]}"; do
    [ -n "$c" ] || continue
    if [ -d "$c/.git" ]; then wd=$c; break; fi
    if [ -d "$c" ] && [ -z "$nogit" ]; then nogit=$c; fi
  done
  if [ -z "$wd" ]; then
    if [ -n "$nogit" ]; then
      printf 'G\037%s\037-\037-\037-\037-\037-\037not-a-checkout\037no .git in this directory\037-\n' "$nogit"
    else
      printf 'G\037%s\037-\037-\037-\037-\037-\037no-checkout\037none of the candidates exist\037-\n' "$workdir"
    fi
  else
    branch=$(git -C "$wd" symbolic-ref --short -q HEAD 2>/dev/null \
              || git -C "$wd" rev-parse --short HEAD 2>/dev/null || echo '-')
    branch=${branch%%$'\n'*}
    if sha=$(git -C "$wd" rev-parse --short HEAD 2>/dev/null); then
      flag=ok; note=-
    else
      sha=-; flag=no-commits
      note="$(git -C "$wd" status --porcelain 2>/dev/null | wc -l | tr -d ' ') staged, no history"
    fi
    dirty=$(git -C "$wd" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    ahead=-; behind=-
    if git -C "$wd" rev-parse --verify -q '@{u}' >/dev/null 2>&1; then
      ab=$(git -C "$wd" rev-list --left-right --count '@{u}...HEAD' 2>/dev/null)
      behind=${ab%%	*}; ahead=${ab##*	}
    elif [ -z "$(git -C "$wd" remote 2>/dev/null)" ]; then
      flag=${flag%,no-commits}${flag:+,}no-origin; flag=${flag#,}; note=${note:--}
    else
      flag=${flag:+,}no-upstream; note=${note:--}
    fi
    fetched=-
    fh=$(git -C "$wd" rev-parse --git-dir 2>/dev/null)/FETCH_HEAD
    [ -r "$fh" ] && fetched=$(( ( $(date +%s) - $(stat -c %Y "$fh" 2>/dev/null || date +%s) ) / 60 ))m
    printf 'G\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
      "$wd" "$branch" "$sha" "$dirty" "$ahead" "$behind" "$flag" "$note" "$fetched"
  fi
fi
PROBE
}

# Transport: local (exec) or ssh. Returns 0 and fills $PROBE_OUT, or sets
# $PROBE_ERR to a machine word. Never hangs: every call is bounded by `timeout`.
probe_host() {
  local host=$1 mode=$2 out err rc wd="$workdir"
  PROBE_OUT=; PROBE_ERR=
  # the local checkout is scanned by --repo below; the candidate list is a
  # remote question, so a missing default is not reported twice.
  [ "$mode" = local ] && wd=
  if [ "$mode" = local ]; then
    out=$(printf '%s' "$(probe_body)" | timeout $((to + 12)) bash -s -- "$tail_n" "$wd" "$tmux_socket" 2>/dev/null); rc=$?
  else
    out=$(printf '%s' "$(probe_body)" |
      timeout $((to + 12)) $SSH_CMD "${SSH_OPTS[@]}" -o ConnectTimeout="$to" "$host" \
        "bash -s -- $tail_n '$wd' '$tmux_socket'" 2>&1); rc=$?
  fi
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then PROBE_ERR=unreachable:timeout; return 1; fi
  if [ $rc -ne 0 ]; then
    case $out in
      *'tailnet policy does not permit'*) PROBE_ERR=refused:tsp-ssh ;;
      *'Permission denied (publickey'*|*'Permission denied'*) PROBE_ERR=refused:pubkey ;;
      *'Host key verification failed'*)   PROBE_ERR=refused:hostkey ;;
      *'Could not resolve hostname'*|*'Name or service not known'*) PROBE_ERR=unreachable:dns ;;
      *'Connection timed out'*|*'timed out'*|*'No route to host'*|*'Connection refused'*) PROBE_ERR=unreachable:timeout ;;
      *'no tmux server'*|*'no server'*)    PROBE_ERR=no-tmux ;;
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

# --- fleet discovery ----------------------------------------------------------
# Tailscale status is the only reachability truth that needs no credential.
peer_rows=()
discover_peers() {
  local json
  json=$(sudo -n "$TS_BIN" status --json 2>/dev/null) || json=
  if [ -z "$json" ]; then
    json=$("$TS_BIN" status --json 2>/dev/null) || return 0
  fi
  printf '%s' "$json" | jq -r --argjson all "$all_peers" '
    def os_ok: (.OS // "") | IN("linux");
    ( .Peer // {} ) | to_entries[]
    | .value as $p
    | select(($p.OS // "") | IN("linux","macOS") | not | not)  # keep linux/macOS
    | select(($p.OS // "") == "linux")
    | select($all == 1 or ($p.Online // false))
    | [ ($p.HostName // .key),
        (if ($p.Online // false) then "online" else "offline" end),
        (($p.LastSeen // "") | .[0:19]),
        (($p.Tags // []) | join(","))
      ] | join("\u001f")' 2>/dev/null
}

# inventory.toml gives role/category for a hostname; optional, never fatal.
inv_lookup() {
  [ -r "$INV" ] || return 0
  awk -v h="$1" '
    /^\[hosts\.[a-zA-Z0-9_-]+\]$/ { name=$0; sub(/^\[hosts\./,"",name); sub(/\]$/,"",name); cur=name; next }
    cur==h && /^role[[:space:]]*=/ { sub(/^role[[:space:]]*=[[:space:]]*/,""); gsub(/"/,""); print substr($0,1,48); exit }
  ' "$INV" 2>/dev/null
}

# --- classification ----------------------------------------------------------
# strict modal shapes: a false positive here sends a human to a pane that needs
# nothing, so only unambiguous prompt text counts.
MODAL_RE='(\(|\[)[yY]/[nN](\)|\])|\(yes/no\)|do you want to (proceed|continue|allow|overwrite|delete|run)|are you sure|press (enter|any key) to (continue|exit|confirm)|(proceed|continue|overwrite|confirm)\?[[:space:]]*$|^[[:space:]]*[❯›»]?[[:space:]]*[0-9]+[.)][[:space:]]+(yes|no)|waiting for (approval|confirmation|input)|allow .* to (access|run|write)|(approve|grant).*(permission|access)\?|permission required|trust the files in this (folder|workspace)|↑↓ select · ↵ confirm|↑↓ select · ←→ 1-4 scope|↑↓ navigate.*select|↑↓ navigate[[:space:]]+enter select|↑↓ navigate[[:space:]]*•[[:space:]]*Enter[[:space:]]+select|── Private input ──|^[[:space:]]*❭[[:space:]]+[0-9]+[.)][[:space:]]|❭[[:space:]]+Allow|Bypass mode|Exec\('
# `Working · 44s` is free-pi's live timer and was the marker whose absence made
# a working pane read UNKNOWN. The vocabulary is shared with pane-watch.sh.
BUSY_RE='esc to interrupt|ctrl\+c to (cancel|interrupt)|press esc to stop|Working ·|Working…|Working\.\.\.|Thinking ·|Running tools ·|Typing ·|editing files'
ERR_RE='Traceback \(most recent|^panic:|^FATAL|fatal error|command not found|No such file or directory'
LIMIT_RE='rate limit|429 Too Many|quota|insufficient (credit|balance)|NEED_AUTH|reconnect|retrying in|context (limit|window)'

state_get() { # key -> "hash<TAB>changed<TAB>seen"
  [ -r "$STATE" ] || return 0
  awk -F'\t' -v k="$1" '$1==k{print $2"\t"$3"\t"$4; exit}' "$STATE" 2>/dev/null
}

# --- run probes ---------------------------------------------------------------
tmpd=$(mktemp -d "${TMPDIR:-/tmp}/fleetpane.XXXXXX") || die "no temp dir"
trap 'rm -rf "$tmpd"' EXIT
local_host=$(hostname -s 2>/dev/null || echo local)

# --- roster: what the fleet DECLARES, per controlling host ---------------------
# .#inventory.panes is the compiled roster (policy: compiled data outranks prose);
# FLEETPANE_ROSTER is the fixture's way in. A roster that cannot be read is a
# missing section, not a failed report: the observed table still answers.
: >"$tmpd/roster.json"; roster_src=
if [ -n "${FLEETPANE_ROSTER:-}" ] && [ -r "${FLEETPANE_ROSTER}" ]; then
  cp "${FLEETPANE_ROSTER}" "$tmpd/roster.json" && roster_src=override
elif command -v nix >/dev/null 2>&1; then
  if ( cd "$ROOT" && timeout 20 nix eval --json .#inventory.panes 2>/dev/null ) >"$tmpd/roster.nix" &&
     jq -e '(type == "array" or type == "object") and (length > 0)' "$tmpd/roster.nix" >/dev/null 2>&1; then
    mv "$tmpd/roster.nix" "$tmpd/roster.json"; roster_src=nix
  fi
fi
roster_rows=$(jq -r '
  # .#inventory.panes is one block for the evaluating host; a topology that
  # compiles several is an array or an object of blocks. Accept all three.
  def blocks:
    if type == "array" then .[]
    elif type == "object" and has("windows") then .
    elif type == "object" then .[]
    else empty end;
  blocks | .host as $ctrl | (.session // "") as $s
  | (.windows // [])[]
  | [ $ctrl, $s, (.window // 0 | tostring), (.name // ""), (.agent // ""),
      (if .absent then "1" else "0" end), (.absent_reason // ""),
      (.host // ""), (.status // "") ] | join("\u001f")
' "$tmpd/roster.json" 2>/dev/null)
[ -z "$roster_src" ] || printf '%s\n' "$roster_rows" >"$tmpd/roster.raw"
: >"$tmpd/hosts"; : >"$tmpd/panes"; : >"$tmpd/git"; : >"$tmpd/notes"

host_names=()
if [ -n "$explicit_hosts" ]; then
  IFS=',' read -r -a host_names <<<"$explicit_hosts"
elif [ "$want_remote" = 1 ]; then
  while IFS=$'\x1f' read -r h st last tags; do
    [ -n "$h" ] || continue
    host_names+=("$h")
    case $st in offline) printf '%s\037%s\037%s\037%s\n' "$h" offline "$last" "$tags" >>"$tmpd/hosts" ;; esac
  done < <(discover_peers)
fi

if [ "$want_local" = 1 ]; then
  if probe_host "$(hostname -s 2>/dev/null || echo local)" local; then
    printf '%s' "$PROBE_OUT" >"$tmpd/local.out"
    printf 'local\037ok\037%s\n' "$(hostname -s 2>/dev/null || echo local)" >>"$tmpd/hosts"
  else
    printf 'local\037%s\037%s\n' "${PROBE_ERR:-refused:unknown}" "$(hostname -s 2>/dev/null || echo local)" >>"$tmpd/hosts"
  fi
fi

# remote probes in parallel: one process per host, bounded, output to files
pids=()
if [ "$want_remote" = 1 ]; then
  for h in "${host_names[@]}"; do
    [ -n "$h" ] || continue
    (
      t0=$(date +%s%N)
      if probe_host "$h" remote; then
        printf '%s' "$PROBE_OUT" >"$tmpd/h.$h.out"
        printf 'remote\037ok\037%s\037%sms\n' "$h" "$(( ($(date +%s%N) - t0) / 1000000 ))" >>"$tmpd/hosts"
      else
        printf 'remote\037%s\037%s\037%sms\n' "${PROBE_ERR:-refused:unknown}" "$h" \
          "$(( ($(date +%s%N) - t0) / 1000000 ))" >>"$tmpd/hosts"
      fi
    ) &
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p" 2>/dev/null; done
fi

# --- parse every host payload into pane/git rows ------------------------------
mkdir -p "$STATE_DIR" 2>/dev/null || true
: >"$tmpd/state.new"

emit_pane() { # <host> <hostname> <tab-row> <tailtext>
  local host=$1 hname=$2 row=$3 tailtext=$4
  local lane wname title cmd cpu alt mode dead tquiet proc
  IFS=$'\t' read -r lane wname title cmd cpu alt mode dead tquiet proc <<<"$row"
  # show the workload, not the shell: bash -> node -> "node"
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
  elif [ "$changed" = "$now" ] && [ "$cpu" != "-" ] && awk -v c="$cpu" 'BEGIN{exit !(c>=1.5)}'; then
    st=BUSY
  elif [ "$quiet" -ge "$quiet_s" ]; then
    st=STALL; flag="unchanged ${quiet}s+"
  fi
  printf '%s\n' "$text" | grep -qE "$ERR_RE" && flag=${flag:+$flag, }err
  # a bare prompt is not a stalled agent: if the deepest process is a shell,
  # IDLE/STALL both mean "nothing running here", so say SHELL instead.
  case $cmd in bash|zsh|sh|fish) case $st in IDLE|STALL|NEW) st=SHELL ;; esac ;; esac

  local tl
  tl=$(printf '%s' "$text" | tail -n 1 | redact | tr -s ' ')
  printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
    "$host" "$lane" "$cmd" "${cpu:--}" "$alt" "$st" "$quiet" "${flag:--}" "${tl:--}" "$title" >>"$tmpd/panes"
}

parse_payload() { # <host-label> <payload-file>
  local host=$1 file=$2
  local hname= wd= branch= sha= dirty= ahead= behind= gflag= gnote= gfetched=
  [ -s "$file" ] || return 0
  while IFS=$'\x1f' read -r tag f1 f2 f3 f4 f5 f6 f7 f8 f9; do
    case $tag in
      H) hname=$f1 ;;
      N) printf '%s\037%s\n' "$host" "$f1" >>"$tmpd/notes" ;;
      G) wd=$f1; branch=$f2; sha=$f3; dirty=$f4; ahead=$f5; behind=$f6
         gflag=$f7; gnote=$f8; gfetched=$f9 ;;
    esac
  done <"$file"
  local cur= tailtext=
  while IFS=$'\x1f' read -r tag f1 f2 f3 f4 f5 f6 f7 f8 f9 f10; do
    case $tag in
      P)
        [ -n "$cur" ] && emit_pane "$host" "$hname" "$cur" "$tailtext"
        cur="$f1"$'\t'"$f2"$'\t'"$f3"$'\t'"$f4"$'\t'"$f5"$'\t'"$f6"$'\t'"$f7"$'\t'"$f8"$'\t'"$f9"$'\t'"$f10"
        tailtext= ;;
      T) tailtext+="$f2"$'\n' ;;
    esac
  done <"$file"
  [ -n "$cur" ] && emit_pane "$host" "$hname" "$cur" "$tailtext"
  if [ -n "$wd" ]; then
    printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
      "$host" "$wd" "$branch" "$sha" "$dirty" "$ahead" "$behind" \
      "${gflag:-ok}" "${gnote:--}" "${gfetched:--}" >>"$tmpd/git"
  fi
}

[ -s "$tmpd/local.out" ] && parse_payload "$(hostname -s 2>/dev/null || echo local)" "$tmpd/local.out"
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

# --- git: is the checkout clean, and how far from origin ----------------------
git_scan() {
  local p=$1 disp branch sha dirty ahead=- behind=- flag= note= gd
  local where; where=$(hostname -s 2>/dev/null || echo local)
  disp=$p
  case $p in "$HOME"/*) disp="~${p#"$HOME"}" ;; esac
  if ! git -C "$p" rev-parse --git-dir >/dev/null 2>&1; then
    printf '%s\037%s\037-\037-\037-\037-\037-\037not-a-checkout\037no .git in this directory\037-\n' \
      "$where" "$disp" >>"$tmpd/git"
    return
  fi
  # symbolic-ref names an unborn branch; rev-parse --abbrev-ref prints "HEAD"
  # and still exits non-zero there, which would put a second line in the field.
  branch=$(git -C "$p" symbolic-ref --short -q HEAD 2>/dev/null \
            || git -C "$p" rev-parse --short HEAD 2>/dev/null || echo '?')
  branch=${branch%%$'\n'*}
  if sha=$(git -C "$p" rev-parse --short HEAD 2>/dev/null); then :; else
    sha=-; flag=no-commits
    note="$(git -C "$p" status --porcelain 2>/dev/null | wc -l | tr -d ' ') staged, no history"
  fi
  dirty=$(git -C "$p" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  if git -C "$p" rev-parse --verify -q '@{u}' >/dev/null 2>&1; then
    local ab; ab=$(git -C "$p" rev-list --left-right --count '@{u}...HEAD' 2>/dev/null)
    behind=${ab%%$'\t'*}; ahead=${ab##*$'\t'}
  elif [ -z "$(git -C "$p" remote 2>/dev/null)" ]; then
    flag=${flag:+$flag,}no-origin; note=${note:-'no remote configured'}
  else
    flag=${flag:+$flag,}no-upstream; note=${note:-'branch not tracking'}
  fi
  gd=$(git -C "$p" rev-parse --git-dir 2>/dev/null)
  local fetched=-; local fh="$gd/FETCH_HEAD"
  [ -r "$fh" ] && fetched=$(( (now - $(stat -c %Y "$fh" 2>/dev/null || echo "$now")) / 60 ))m
  printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
    "$where" "$disp" "$branch" "$sha" "$dirty" "$ahead" "$behind" "${flag:-ok}" "${note:--}" "${fetched:--}" >>"$tmpd/git"
}

repo_list=()
if [ -n "$repos" ]; then
  IFS=',' read -r -a repo_list <<<"$repos"
else
  while IFS= read -r d; do
    repo_list+=("${d%/.git}")
  done < <(find "$HOME" -maxdepth 3 -name .git -type d \
             -not -path '*/node_modules/*' -not -path '*/.cache/*' -not -path '*/nix/store/*' 2>/dev/null)
fi
for r in "${repo_list[@]}"; do
  [ -n "$r" ] && [ -d "$r" ] && git_scan "${r/#\~/$HOME}"
done

# --- xs: live claims and their outcomes --------------------------------------
# The Go client owns the credential, the read, the liveness rule and the
# staleness window; this block only turns its JSON envelope into the two TSV
# tables the renderer and the roster join already read. FLEETPANE_XS_CLI
# overrides the command (the alias is `xs` when the umbrella is installed).
XS_CLI=${FLEETPANE_XS_CLI:-os xs}
: >"$tmpd/xs"; : >"$tmpd/agents"; xs_state=ok; xs_meta=
read -r -a xs_cli <<<"$XS_CLI"
xs_err=$tmpd/xs-err
# One GET: live rows and the newest turn per source come from the same page.
body=$("${xs_cli[@]}" live --format json --with-agents --stale-min "$stale_min" 2>"$xs_err")
if [ -z "$body" ]; then
  # The client's own words decide the state: a missing bearer is not the same
  # report as an unreachable shim, and `unavailable:no-token` is the state the
  # renderer already explains.
  if grep -q 'no bearer token' "$xs_err" 2>/dev/null; then
    xs_state=unavailable:no-token
  else
    xs_state=unavailable:no-answer
  fi
elif ! printf '%s' "$body" | jq -e '.live' >/dev/null 2>&1; then
  xs_state="unavailable:$(printf '%s' "$body" | jq -r '.error // "bad-body"' 2>/dev/null | head -1)"
else
  printf '%s' "$body" | jq -r --argjson now "$now" '
    (.live // [])[]
    | .turn as $t
    | [ $t.ts,
        (($now - ($t.ts | fromdateiso8601? // $now)) | tostring),
        (($t.outcome // "?") | split(" ")[0] | sub(":$"; "")),
        ($t.source // "-"),
        (($t.subject // "-") | gsub("[\t\n]"; " ") | .[0:60]),
        (($t.rationale // "") | gsub("[\t\n]"; " ") | .[0:60]),
        (if .stale then "stale" else "live" end)
      ] | join("\u001f")' >"$tmpd/xs" 2>/dev/null
  xs_meta=$(printf '%s' "$body" | jq -r '"\(.count // 0) scanned / \(.scanned // 0) frames"' 2>/dev/null)
  # the roster joins a pane to its AGENT, never its window name, so the newest
  # turn per source is the second reading of the same envelope.
  printf '%s' "$body" | jq -r '
    (.agents // [])[]
    | [ (.source // "-"), (.ts // ""),
        ((.outcome // "?") | split(" ")[0] | sub(":$"; "")),
        (.subject // "-") ] | join("\u001f")' >"$tmpd/agents" 2>/dev/null
fi

# --- fleet health fallback (no credential, one HTTP call) --------------------
health=; health_down=
: >"$tmpd/svc"
if [ "$want_health" = 1 ] && [ "$want_remote" = 1 ]; then
  hbody=$(curl -sS --max-time 5 "$GATUS" 2>/dev/null)
  if [ -n "$hbody" ]; then
    health=$(printf '%s' "$hbody" | jq -r '
      [ .[] | select((.results|length) > 0) | .results[-1].success ] as $s
      | "\($s|map(select(.==true))|length)/\($s|length) up"' 2>/dev/null)
    health_down=$(printf '%s' "$hbody" | jq -r '
      [ .[] | select((.results|length) > 0) | select(.results[-1].success != true) | .name ] | join(", ")' 2>/dev/null)
    # per-host service coverage is the honest fallback when ssh is refused:
    # the host can be perfectly healthy and still not let us in.
    printf '%s' "$hbody" | jq -r '
      .[] | select((.results|length) > 0)
      | [ (.group // "?"), (if .results[-1].success == true then "up" else "down" end),
          (.name // "?") ] | join("\u001f")' 2>/dev/null |
      awk -F'\037' '{tot[$1]++; if ($2=="up") up[$1]++; else dn[$1]=dn[$1]?", "$3:$3}
        END {for (h in tot) { d=dn[h]; sub(/^, /,"",d);
              printf "%s\037%s\037%s\037%s\n", h, up[h]+0, tot[h], d }}' >"$tmpd/svc"
  fi
fi

# --- roster join: a declared window -> the observed pane, or the reason it is not
# A declaration is not evidence and evidence is not a declaration: this keeps both
# columns apart. ABSENT comes from the roster and is a fact about the lane (quota,
# retired), MISSING is "declared here and not open", UNREAD is "the block belongs
# to a host we could not read from here" — the three words main's fleetpane uses.
: >"$tmpd/roster.rows"
if [ -s "$tmpd/roster.raw" ]; then
  while IFS=$'\x1f' read -r ctrl sess win name agent absent reason rhost rstatus; do
    [ -n "$ctrl" ] || continue
    obs=$(awk -F'\037' -v h="$ctrl" -v k="$sess:$win" '$1 == h && index($2, k ".") == 1 {print $6; exit}' "$tmpd/panes")
    st=; note=
    if [ "$absent" = 1 ]; then st=ABSENT; note=$reason
    elif [ -n "$obs" ]; then st=$obs
    elif awk -F'\037' -v h="$ctrl" '$2=="ok" && $3==h {f=1} END {exit !f}' "$tmpd/hosts"; then st=MISSING
    else
      st=UNREAD
      note=$(awk -F'\037' -v h="$ctrl" '$3==h {print $2; exit}' "$tmpd/hosts")
      [ -n "$note" ] || note="block belongs to $ctrl"
    fi
    claim=-; newest=-
    if [ -n "$agent" ]; then
      c=$(awk -F'\037' -v a="$agent" '$4==a {print $5; exit}' "$tmpd/xs")
      [ -n "$c" ] && claim=$c
      n=$(awk -F'\037' -v a="$agent" '$1==a {printf "%s %s", substr($2,12,5), $3; exit}' "$tmpd/agents")
      [ -n "$n" ] && newest=$n
    fi
    printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' \
      "$ctrl" "$sess" "$win" "$name" "$agent" "$st" "$note" "$claim" "$newest" >>"$tmpd/roster.rows"
  done <"$tmpd/roster.raw"
fi
r_total=$(wc -l <"$tmpd/roster.rows" | tr -d ' ')
r_absent=$(awk -F'\037' '$6=="ABSENT"' "$tmpd/roster.rows" | wc -l | tr -d ' ')
r_missing=$(awk -F'\037' '$6=="MISSING"' "$tmpd/roster.rows" | wc -l | tr -d ' ')
r_unread=$(awk -F'\037' '$6=="UNREAD"' "$tmpd/roster.rows" | wc -l | tr -d ' ')
r_undeclared=0
if [ -s "$tmpd/roster.rows" ]; then
  r_undeclared=$(awk -F'\037' '
    NR==FNR { k[$1"|"$2":"$3]=1; next }
    { split($2, a, "."); if (!(($1"|"a[1]) in k)) n++ }
    END { print n + 0 }' <(cut -f1,2,3 "$tmpd/roster.rows") "$tmpd/panes")
fi

# --- render ------------------------------------------------------------------
fmt_age() { case $1 in ''|-) printf '     - ' ;; *) local s=$1
  if [ "$s" -lt 60 ]; then printf '%5ss' "$s"
  elif [ "$s" -lt 3600 ]; then printf '%5sm' "$((s/60))"
  elif [ "$s" -lt 86400 ]; then printf '%5sh' "$((s/3600))"
  else printf '%5sd' "$((s/86400))"; fi ;; esac; }

state_color() { case $1 in
  BUSY) printf '%s' "$C_GRN" ;; MODAL|DEAD) printf '%s' "$C_RED" ;;
  STALL) printf '%s' "$C_YEL" ;; NEW) printf '%s' "$C_CYA" ;; *) printf '%s' "$C_DIM" ;; esac; }

trunc() { local w=$1; shift; local s="$*"; [ "${#s}" -gt "$w" ] && printf '%s…' "${s:0:$((w-1))}" || printf '%s' "$s"; }

count_state() { awk -F'\037' -v s="$1" '$6==s' "$tmpd/panes" 2>/dev/null | wc -l | tr -d ' '; }

attention=()
collect_attention() {
  local host lane cmd cpu alt st qt flag last title
  while IFS=$'\x1f' read -r host lane cmd cpu alt st qt flag last title; do
    [ -n "$lane" ] || continue
    case $st in MODAL|DEAD) attention+=("$st $host:$lane ${flag:-}") ;;
                 STALL) attention+=("STALL $host:$lane ${flag:-}") ;; esac
    case $flag in *err*) attention+=("ERR $host:$lane") ;; esac
  done <"$tmpd/panes"
  while IFS=$'\x1f' read -r ts age outcome source subject rat flag; do
    [ -n "${age:-}" ] || continue
    local mark=
    case $outcome in blocked*|failed*) mark="XS-$outcome" ;; esac
    [ "${flag:-}" = stale ] && mark="${mark:+$mark+}stale"
    [ -n "$mark" ] && attention+=("$mark $source ${subject}")
  done <"$tmpd/xs"
  # a host we cannot reach at all is attention; a standing ACL refusal is not
  # (it would make the exit code permanently 1 and hide the real signals).
  while IFS=$'\x1f' read -r via st host detail; do
    [ -n "$via" ] || continue
    case $st in unreachable:*|offline) attention+=("HOST $host $st ${detail:-}") ;; esac
  done <"$tmpd/hosts"
  while IFS=$'\x1f' read -r where disp branch sha dirty ahead behind flag note fetched; do
    [ -n "$disp" ] || continue
    case $flag in
      *not-a-checkout*) attention+=("GIT $where:$disp not-a-checkout") ;;
      *no-commits*)     attention+=("GIT $disp no-commits, ${dirty} staged") ;;
      *no-checkout*)    : ;;   # a default candidate that is simply not there
      *)
        case ${dirty:-} in ''|-|*[!0-9]*) : ;; *) [ "$dirty" -gt 0 ] && attention+=("GIT $disp ${dirty} dirty") ;; esac
        case ${ahead:-} in ''|-|*[!0-9]*) : ;; *) [ "$ahead" -gt 0 ] && attention+=("GIT $disp ahead ${ahead}") ;; esac
        case $flag in *no-origin*|*no-upstream*) attention+=("GIT $disp $flag") ;; esac ;;
    esac
  done <"$tmpd/git"
}
collect_attention

n_panes=$(wc -l <"$tmpd/panes" | tr -d ' ')
n_busy=$(count_state BUSY); n_modal=$(count_state MODAL)
n_stall=$(count_state STALL); n_dead=$(count_state DEAD)
n_xs=$(grep -c . "$tmpd/xs" 2>/dev/null || echo 0)
n_hosts_ok=$(awk -F'\037' '$2=="ok"' "$tmpd/hosts" | wc -l | tr -d ' ')
n_refused=$(awk -F'\037' '$2 ~ /^refused/' "$tmpd/hosts" | wc -l | tr -d ' ')
n_down=$(awk -F'\037' '$2 ~ /^unreachable|^offline/' "$tmpd/hosts" | wc -l | tr -d ' ')
n_dirty=$(awk -F'\037' '($5+0>0) && $8 !~ /no-commits|not-a-checkout|no-checkout/' "$tmpd/git" | wc -l | tr -d ' ')
n_nochk=$(awk -F'\037' '$8 ~ /not-a-checkout|no-checkout/' "$tmpd/git" | wc -l | tr -d ' ')
short_host=$(hostname -s 2>/dev/null || echo host)

if [ "$fmt" = json ]; then
  jq -Rn --arg ts "$stamp" --arg host "$short_host" --arg version "$VERSION" \
    --arg xs "$xs_state" --arg xsmeta "$xs_meta" --arg health "$health" \
    --rawfile hosts "$tmpd/hosts" --rawfile panes "$tmpd/panes" \
    --rawfile git "$tmpd/git" --rawfile xsr "$tmpd/xs" --rawfile notes "$tmpd/notes" \
    --rawfile roster "$tmpd/roster.rows" --arg rsrc "${roster_src:-none}" '
    def rows: split("\n") | map(select(length>0) | split("\u001f"));
    def num: if . == null or . == "-" or . == "" then null else tonumber? end;
    { ts:$ts, host:$host, version:$version, read_only:true,
      hosts:   ($hosts|rows|map({via:.[0],status:.[1],host:.[2],detail:(.[3]//"")})),
      panes:   ($panes|rows|map({host:.[0],lane:.[1],cmd:.[2],cpu_pct:(.[3]|num),
                                 alt_screen:(.[4]=="1"),state:.[5],quiet_s:(.[6]|num),
                                 flag:.[7],last:.[8],title:.[9]})),
      git:     ($git|rows|map({host:.[0],path:.[1],branch:.[2],sha:.[3],dirty:(.[4]|num),
                               ahead:(.[5]|num),behind:(.[6]|num),flag:.[7],note:.[8],fetched:.[9]})),
      roster:  {source:$rsrc, declared:(($roster|rows|length)),
                rows:(($roster|rows|map({control:.[0],session:.[1],window:.[2],name:.[3],
                     agent:.[4],state:.[5],note:.[6],claim:.[7],newest:.[8]})))},
      xs:      {state:$xs, meta:$xsmeta,
                live:($xsr|rows|map({ts:.[0],age_s:(.[1]|num),outcome:.[2],source:.[3],
                                     subject:.[4],rationale:.[5],freshness:.[6]}))},
      health:  (if $health == "" then null else $health end),
      notes:   ($notes|rows|map({host:.[0],note:.[1]})),
      counts:  {panes:($panes|rows|length),
                dirty_repos:([$git|rows[]|select((.[4]|num // 0)>0) | select(.[7]|test("no-commits")|not)]|length),
                not_a_checkout:([$git|rows[]|select(.[7]|test("no-commits|not-a-checkout|no-checkout"))]|length)} }
  '
  [ ${#attention[@]} -gt 0 ] && exit 1
  exit 0
fi

if [ "$fmt" = ledger ]; then
  printf 'fleetpane %s %s panes=%s busy=%s modal=%s stall=%s roster=%s(absent%s,missing%s,unread%s) git_dirty=%s xs=%s/%s hosts=%sok,%srefused,%sdown%s\n' \
    "$stamp" "$short_host" "$n_panes" "$n_busy" "$n_modal" "$n_stall" \
    "${r_total:-0}" "${r_absent:-0}" "${r_missing:-0}" "${r_unread:-0}" "$n_dirty" \
    "$n_xs" "$xs_state" "$n_hosts_ok" "$n_refused" "$n_down" \
    "$([ ${#attention[@]} -gt 0 ] && printf ' ATTENTION=%s' "${#attention[@]}")"
  for a in "${attention[@]}"; do printf '  ! %s\n' "$a"; done
  [ ${#attention[@]} -gt 0 ] && exit 1
  exit 0
fi

# table
printf '%s%s%s  %s  %s· read-only, no restarts%s\n' \
  "$C_B" "fleetpane $VERSION" "$C_RST" "$stamp" "$C_DIM" "$C_RST"
printf '%s  panes %s · busy %s · modal %s · stall %s · roster %s · xs live %s · git dirty %s%s\n' \
  "$short_host" "$n_panes" "$n_busy" "$n_modal" "$n_stall" \
  "${r_total:-0}$([ "${r_absent:-0}" -gt 0 ] && printf ',%s absent' "$r_absent")$([ "${r_unread:-0}" -gt 0 ] && printf ',%s unread' "$r_unread")" "$n_xs" \
  "${n_dirty}$([ "${n_nochk:-0}" -gt 0 ] 2>/dev/null && printf ' (+%s not-a-checkout)' "$n_nochk")" \
  "${health:+ · health $health}${health_down:+ (down: $health_down)}"

printf '\n%sHOSTS%s\n' "$C_B" "$C_RST"
while IFS=$'\x1f' read -r via st h detail; do
  [ -n "$via" ] || continue
  case $st in
    ok) col=$C_GRN ;;
    refused:*) col=$C_YEL ;;
    *) col=$C_RED ;;
  esac
  # service coverage for this host, if the monitor covers it
  svcd=
  if [ -s "$tmpd/svc" ]; then
    svcd=$(awk -F'\037' -v h="$h" '$1==h{printf "svc %s/%s%s", $2, $3, ($4!=""?" ("$4" down)":""); exit}' "$tmpd/svc")
  fi
  printf '  %-18s %-14s %s%-24s%s %-10s %s\n' "$via" "$h" "$col" "$st" "$C_RST" \
    "${detail:-}" "$(trunc 44 "$svcd")"
done <"$tmpd/hosts"

printf '\n%sPANES%s %s(host lane cmd state quiet flag · last line)%s\n' "$C_B" "$C_RST" "$C_DIM" "$C_RST"
if [ "$n_panes" = 0 ]; then
  printf '  %snone readable — every host refused before tmux%s\n' "$C_DIM" "$C_RST"
else
  printf '  %s%-10s %-20s %-12s %-6s %-6s %-16s %s%s\n' "$C_DIM" HOST LANE CMD STATE QUIET FLAG LAST "$C_RST"
  while IFS=$'\x1f' read -r host lane cmd cpu alt st qt flag last title; do
    [ -n "$lane" ] || continue
    col=$(state_color "$st")
    printf '  %-10s %-20s %-12s %s%-6s%s %s %-16s %s%s%s\n' \
      "$(trunc 10 "$host")" "$(trunc 20 "$lane")" "$(trunc 12 "$cmd")" \
      "$col" "$st" "$C_RST" "$(fmt_age "$qt")" "$(trunc 16 "${flag:--}")" \
      "$C_DIM" "$(trunc 40 "${last:-}")" "$C_RST"
  done <"$tmpd/panes"
fi

if [ -s "$tmpd/roster.rows" ]; then
  printf '\n%sROSTER%s %sdeclared %s · absent %s · missing %s · unread %s · undeclared %s%s\n' \
    "$C_B" "$C_RST" "$C_DIM" "$r_total" "$r_absent" "$r_missing" "$r_unread" "$r_undeclared" "$C_RST"
  printf '  %s%-8s %-3s %-13s %-10s %-7s %-12s %-11s %s%s\n' \
    "$C_DIM" HOST WIN NAME AGENT STATE CLAIM NEWEST NOTE "$C_RST"
  while IFS=$'\x1f' read -r ctrl sess win name agent st note claim newest; do
    [ -n "$ctrl" ] || continue
    case $st in ABSENT|MISSING) col=$C_RED ;; UNREAD) col=$C_YEL ;;
                 BUSY|MODAL) col=$C_GRN ;; *) col=$C_DIM ;; esac
    printf '  %-8s %-3s %-13s %-10s %s%-7s%s %-12s %-11s %s%s%s\n' \
      "$(trunc 8 "$ctrl")" "$(trunc 3 "$win")" "$(trunc 13 "${name:--}")" "$(trunc 10 "${agent:--}")" \
      "$col" "$st" "$C_RST" "$(trunc 12 "$claim")" "$(trunc 11 "$newest")" \
      "$C_DIM" "$(trunc 40 "$note")" "$C_RST"
  done <"$tmpd/roster.rows"
else
  printf '\n%sROSTER%s %sunavailable — nix eval .#inventory.panes gave nothing; the observed table is the whole answer%s\n' \
    "$C_B" "$C_RST" "$C_YEL" "$C_RST"
fi

printf '\n%sGIT%s %s(branch sha dirty ahead/behind · fetched)%s\n' "$C_B" "$C_RST" "$C_DIM" "$C_RST"
while IFS=$'\x1f' read -r where disp branch sha dirty ahead behind flag note fetched; do
  [ -n "$disp" ] || continue
  case $flag in
    ok) case ${dirty:-0} in ''|-|*[!0-9]*) col=$C_YEL ;; *) [ "$dirty" -gt 0 ] && col=$C_YEL || col=$C_GRN ;; esac ;;
    *) col=$C_YEL ;;
  esac
  [ "$where" = "$(hostname -s 2>/dev/null || echo local)" ] || disp="$where:$disp"
  printf '  %-30s %-14s %-8s %s%-6s %s/%s%s %-16s %s%s %s\n' \
    "$(trunc 30 "$disp")" "$(trunc 14 "$branch")" "$sha" \
    "$col" "${dirty:-0}" "${ahead:--}" "${behind:--}" "$C_RST" "$flag" \
    "${note:-}" "$([ "${fetched:--}" != - ] && printf 'fetched %s' "$fetched")"
done <"$tmpd/git"

printf '\n%sXS%s live claims  %s%s%s\n' "$C_B" "$C_RST" "$C_DIM" \
  "$( [ "$xs_state" = ok ] && printf '%s · %s' "$XS_URL" "$xs_meta" || printf '%s' "$xs_state")" "$C_RST"
if [ "$xs_state" != ok ]; then
  case $xs_state in
    *no-token*) printf '  %sno bearer token on this host — set AGENT_TURNS_TOKEN or ~/.config/fleet/env%s\n' "$C_YEL" "$C_RST" ;;
    *) printf '  %s%s — pane table above is the only signal%s\n' "$C_YEL" "$xs_state" "$C_RST" ;;
  esac
elif [ "$n_xs" = 0 ]; then
  printf '  %snothing live (scanned %s)%s\n' "$C_DIM" "$xs_meta" "$C_RST"
else
  printf '  %s%-6s %-12s %-18s %s%s\n' "$C_DIM" AGE OUTCOME SOURCE SUBJECT "$C_RST"
  while IFS=$'\x1f' read -r ts age outcome source subject rat flag; do
    [ -n "${age:-}" ] || continue
    case $outcome in blocked*|failed*) col=$C_RED ;; *) [ "$flag" = stale ] && col=$C_YEL || col=$C_GRN ;; esac
    printf '  %s %s%-12s%s %-18s %s%s%s\n' "$(fmt_age "$age")" "$col" "$(trunc 12 "$outcome")" "$C_RST" \
      "$(trunc 18 "$source")" "$(trunc 52 "$subject")" \
      "$([ "$flag" = stale ] && printf ' %s(stale)' "$C_DIM")" "$C_RST"
  done <"$tmpd/xs"
fi

if [ ${#attention[@]} -gt 0 ]; then
  printf '\n%sATTENTION%s %s\n' "$C_B$C_RED" "$C_RST" "${#attention[@]} item(s)"
  for a in "${attention[@]}"; do printf '  %s!%s %s\n' "$C_RED" "$C_RST" "$(printf '%s' "$a" | redact)"; done
else
  printf '\n%sATTENTION%s none\n' "$C_B$C_GRN" "$C_RST"
fi
[ ${#attention[@]} -gt 0 ] && exit 1
exit 0
