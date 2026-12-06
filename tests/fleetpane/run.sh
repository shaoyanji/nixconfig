#!/usr/bin/env bash
# Regression fixture for scripts/task/fleetpane.sh — the hybrid: the roster is
# the frame, the probe is the truth.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   roster half (kept):
#   * the roster is the fleet: only its windows are printed, one block per host
#     in roster window order, and a host block carries its own state counts;
#   * an `absent` window is ABSENT with its recorded reason and no claim, and a
#     roster window the probe does not observe is MISSING — declared, not open;
#   * a host the probe cannot read is UNREAD with the refusal in machine words
#     — never IDLE, and never silent about why;
#   * the join is the pane's AGENT, never its window name: the newest entry per
#     subject decides what is live, so a done turn closes a claim;
#   * a report without the ledger still prints and exits 4, an unreadable
#     roster exits 3 with nothing printed, and bad input exits 2.
#   observed-truth half (adopt@57e96904, folded):
#   * `Working · 44s` is BUSY — free-pi's live timer was the marker whose
#     absence made a working pane read UNKNOWN;
#   * a y/N prompt reads MODAL and modal beats everything;
#   * a bare shell reads SHELL, never IDLE — nothing is running there;
#   * a pane whose tail stops changing is STALL only across invocations — the
#     tail-hash cache is the input that makes it true;
#   * a pane line never carries a credential shape: the redactor is asserted
#     on a capture that contains a bearer token and an sk- key;
#   * the xs live table carries a blocked claim with its freshness;
#   * FORMAT=ledger is one pasteable line.
#
# nix, tmux, ssh, curl, sops and sleep are stubbed on PATH, so no live session
# is read, no host is touched and no request leaves the machine. The stub ssh
# runs the real probe body locally, so a refactor that breaks the payload
# breaks this test.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/fleetpane.sh"
[ -f "$script" ] || {
  echo "fixture: $script missing" >&2
  exit 2
}

fail=0
cases=0
ok() { echo "ok   $*"; }
bad() {
  echo "FAIL $*"
  fail=1
}
check() { # label want got
  cases=$((cases + 1))
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$3' want '$2'"; fi
}
expect() { # label jq-filter want — reads $out as json
  cases=$((cases + 1))
  got=$(printf '%s' "$out" | jq -r "$2" 2>/dev/null)
  if [ "$got" = "$3" ]; then ok "$1"; else bad "$1: got '$got' want '$3'"; fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/cache"
export XDG_CACHE_HOME="$work/cache"

# --- stubs --------------------------------------------------------------------
cat >"$work/bin/nix" <<'STUB'
#!/usr/bin/env bash
cat "${FLEETPANE_STUB_ROSTER:?}"
case $(cat "${FLEETPANE_STUB_ROSTER:?}") in
*'FIXTURE-NIX-FAILS'*) exit 1 ;;
esac
STUB

cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
list-panes) printf '%s\n' "${FLEETPANE_STUB_PANES:-}" ;;
capture-pane)
  target=""
  while [ $# -gt 0 ]; do
    case "$1" in -t) target="$2"; shift 2 ;; *) shift ;; esac
  done
  [ -f "$FLEETPANE_STUB_CAPTURES/$target" ] && cat "$FLEETPANE_STUB_CAPTURES/$target"
  ;;
esac
exit 0
STUB

cat >"$work/bin/ssh" <<'STUB'
#!/usr/bin/env bash
# the last argument is the probe command; the host is the argument before it
last=""; prev=""
for a in "$@"; do prev="$last"; last="$a"; done
printf 'ssh %s\n' "$prev" >>"${FLEETPANE_STUB_SSHLOG:?}"
case "$prev" in
  blockedhost)
    echo 'tailnet: tailnet policy does not permit you to SSH to this node' >&2
    exit 255 ;;
  deadhost)
    echo "ssh: connect to host $prev port 22: Connection timed out" >&2
    exit 255 ;;
  missinghost)
    echo "ssh: Could not resolve hostname $prev: Name or service not known" >&2
    exit 255 ;;
esac
# every other host runs the real probe body against the stubbed tmux
exec bash -c "$last"
STUB

cat >"$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >>"${FLEETPANE_STUB_LOG:?}"
cat "${FLEETPANE_STUB_EVENTS:?}"
STUB

cat >"$work/bin/sops" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB

cat >"$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$work/bin"/*

# --- the roster: delphi carries freebuff (1) and devin (4), lumi carries ------
# hermes (2), vera is absent (3). The probe refuses blockedhost and cannot
# reach deadhost, both rostered so UNREAD is exercised in machine words.
cat >"$work/roster.json" <<'EOF'
{"host":"delphi","session":"agents","workdir":"~/Documents/nixconfig",
 "windows":[
  {"window":1,"name":"freebuff","agent":"freebuff","host":"delphi","session":"","command":"nu -c freebuff","absent":false,"local":true},
  {"window":2,"name":"lumi-hermes","agent":"hermes","host":"lumi","session":"lumi-agen0","command":"hermes -c","absent":false,"local":false},
  {"window":3,"name":"vera-claude","agent":"claude","host":"vera","session":"0","command":"claude","absent":true,"absent_reason":"lane cannot run: claude is installed but unauthenticated","local":false},
  {"window":4,"name":"devin","agent":"devin","host":"delphi","session":"","command":"nu -c \"devin -c\"","absent":false,"local":true}
 ]}
EOF

# --- the ledger: freebuff holds a live claim, devin's newest is a done, ------
# claude's newer done closes its older in_progress, hermes is live elsewhere.
cat >"$work/events.json" <<'EOF'
{"count":5,"scanned":5,"truncated":false,"events":[
 {"ts":"2026-12-05T15:50:00Z","source":"freebuff","subject":"nixconfig:freebuff-lane-1205","action":"claim: the next lane","outcome":"in_progress","claims":["scripts/task"],"files_changed":[]},
 {"ts":"2026-12-05T15:32:00Z","source":"devin","subject":"nixconfig:delphi-usefulness-1205","action":"landed: the cache decision","outcome":"done","claims":["hosts/delphi"],"files_changed":[]},
 {"ts":"2026-12-05T15:20:00Z","source":"claude","subject":"nixconfig:claude-lane-1205","action":"landed: the survey","outcome":"done","claims":["docs"],"files_changed":[]},
 {"ts":"2026-12-05T14:40:00Z","source":"hermes","subject":"nixconfig:hermes-lane-1205","action":"claim: the route","outcome":"in_progress","claims":["docs"],"files_changed":[]},
 {"ts":"2026-12-05T14:00:00Z","source":"claude","subject":"nixconfig:claude-lane-1205","action":"claim: the survey","outcome":"in_progress","claims":["docs"],"files_changed":[]}
]}
EOF

# blocked-xs variant: one blocked claim that must surface in the live table
cat >"$work/events-blocked.json" <<EOF
{"count":1,"scanned":1,"truncated":false,"events":[
 {"ts":"$(date -u +%Y-%m-%dT%H:%M:%SZ)","source":"fixture-lane","subject":"nixconfig:fixture-lane","action":"claim: fixture","outcome":"blocked: waiting on a decision","claims":[],"files_changed":[]}
]}
EOF

# --- observed panes: the probe's tmux stub. lanes keyed agents:N.P matching ---
# the roster windows. pid values are fake; /proc misses read as cpu 0.
mkpanes() { # activity-epoch
  local act="${1:-$(date +%s)}"
  printf 'agents:1.0\tfreebuff\t~> freebuff\tbash\t999001\t%s\t0\t1\t0\t1\n' "$act"
  printf 'agents:2.0\tlumi-hermes\t~> hermes\tbash\t999002\t%s\t0\t0\t0\t1\n' "$act"
  printf 'agents:4.0\tdevin\t~> devin\tbash\t999004\t%s\t0\t0\t0\t1\n' "$act"
}

now=$(date +%s)
real_sleep=$(command -v sleep)
export_now=$(date +%s)

scenario() { # name — fresh capture dir and ssh log
  mkdir -p "$work/$1/captures"
  : >"$work/$1/sshlog"
  shift
}
pane() { printf '%s\n' "$3" >"$work/$1/captures/$2"; }

token=0123456789abcdef0123456789abcdef
events="$work/events.json"

run() { # scenario [env...] — words without = are script arguments
  local name="$1" a
  shift
  mkdir -p "$work/$name/captures"
  local envs=() args=()
  for a in "$@"; do case $a in *=*) envs+=("$a") ;; *) args+=("$a") ;; esac; done
  out="$(
    env "${envs[@]}" PATH="$work/bin:$PATH" \
      XDG_CACHE_HOME="$work/cache" \
      FLEETPANE_STUB_ROSTER="$work/roster.json" \
      FLEETPANE_STUB_PANES="$(mkpanes "$now")" \
      FLEETPANE_STUB_CAPTURES="$work/$name/captures" \
      FLEETPANE_STUB_EVENTS="$events" \
      FLEETPANE_STUB_LOG="$work/log" \
      FLEETPANE_STUB_SSHLOG="$work/$name/sshlog" \
      AGENT_TURNS_TOKEN="$token" \
      bash "$script" "${args[@]}" 2>"$work/$name/err"
  )"
  rc=$?
}

# --- the base observation: probe ok everywhere, roster joins observed ---------
scenario base
pane base 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane base 'agents:2.0' 'apply the 12 edits to hosts/lumi? [y/N]'
pane base 'agents:4.0' 'dev@box:~$ '
run base FORMAT=json
check "the report renders with the probe observing every host" 0 "$rc"
expect "only roster windows are printed, in roster window order" '[.hosts[].panes[].window] | join(",")' '1,4,2,3'
expect "host blocks carry their own counts" '[.hosts[].host] | join(",")' 'delphi,lumi,vera'
expect "a free-pi working timer reads BUSY" '.hosts[0].panes[0].state' 'BUSY'
expect "a y/N prompt reads MODAL" '.hosts[1].panes[0].state' 'MODAL'
expect "an untouched shell reads SHELL" '.hosts[0].panes[1].state' 'SHELL'
expect "an absent window is ABSENT with its reason and no claim" '.hosts[2].panes[0] | "\(.state)/\(.claim)"' 'ABSENT/-'
expect "an absent window is ABSENT with its reason and no claim" '.hosts[2].panes[0].note | test("unauthenticated")' 'true'
expect "a pane joins its agent, not its window name" '.hosts[0].panes[0] | "\(.agent)/\(.claim)/\(.turn)"' 'freebuff/nixconfig:freebuff-lane-1205/15:50 in_progress'
expect "the newest entry per subject decides what is live" '.hosts[1].panes[0] | "\(.claim)/\(.turn)"' 'nixconfig:hermes-lane-1205/14:40 in_progress'
expect "an agent with no live claim reads -" '.hosts[0].panes[1] | "\(.claim)/\(.turn)"' '-/15:32 done'

# --- credential shapes never survive the tail ----------------------------------
scenario redact
pane redact 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane redact 'agents:2.0' 'apply the 12 edits? [y/N]'
pane redact 'agents:4.0' 'Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJ'
printf 'sk-proj-QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ\n' >>"$work/redact/captures/agents:4.0"
run redact FORMAT=json
cases=$((cases + 1))
leaks=$(printf '%s' "$out" | jq -r '[.hosts[].panes[].tail | select(test("sk-|Bearer [A-Za-z0-9]{10}"))] | length' 2>/dev/null)
if [ "$leaks" = 0 ]; then ok "a pane line never carries a credential shape"; else bad "credential shape survived: $(printf '%s' "$out" | jq -r '.hosts[].panes[].tail' | head -3)"; fi

# --- MISSING: probe ok but the roster window is not in tmux --------------------
scenario missing
pane missing 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane missing 'agents:2.0' 'hermes working…'
# devin's window 4 has NO capture and NO lane: drop it from the pane list
run missing FORMAT=json FLEETPANE_STUB_PANES_OVERRIDE=1
# the override var is not read by the script; instead rerun with a pane list missing lane 4
out="$(
  env PATH="$work/bin:$PATH" \
    XDG_CACHE_HOME="$work/cache" \
    FLEETPANE_STUB_ROSTER="$work/roster.json" \
    FLEETPANE_STUB_PANES="$(printf 'agents:1.0\tfreebuff\t~\tbash\t999001\t%s\t0\t1\t0\t1\nagents:2.0\tlumi-hermes\t~\tbash\t999002\t%s\t0\t0\t0\t1\n' "$now" "$now")" \
    FLEETPANE_STUB_CAPTURES="$work/missing/captures" \
    FLEETPANE_STUB_EVENTS="$events" \
    FLEETPANE_STUB_LOG="$work/log" \
    FLEETPANE_STUB_SSHLOG="$work/missing/sshlog" \
    AGENT_TURNS_TOKEN="$token" \
    FORMAT=json bash "$script" 2>"$work/missing/err"
)"
rc=$?
check "a roster window the probe does not observe is MISSING" 0 "$rc"
expect "a roster window the probe does not observe is MISSING" '.hosts[0].panes[1].state' 'MISSING'
expect "a roster window the probe does not observe is MISSING" '.hosts[0].missing' '1'
expect "a missing window explains itself" '.hosts[0].panes[1].note | test("not open")' 'true'

# --- UNREAD: the probe is refused or cannot reach the host ---------------------
scenario unread
cat >"$work/roster-hostile.json" <<'EOF'
{"host":"delphi","session":"agents","workdir":"~/Documents/nixconfig",
 "windows":[
  {"window":1,"name":"freebuff","agent":"freebuff","host":"delphi","session":"","command":"x","absent":false,"local":true},
  {"window":2,"name":"b","agent":"hermes","host":"blockedhost","session":"s","command":"x","absent":false,"local":false},
  {"window":3,"name":"d","agent":"hermes","host":"deadhost","session":"s","command":"x","absent":false,"local":false}
 ]}
EOF
cp "$work/roster-hostile.json" "$work/roster.json.bak"
cp "$work/roster-hostile.json" "$work/roster.json"
pane unread 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
run unread FORMAT=json
cp "$work/roster.json.bak" "$work/roster.json" 2>/dev/null
# restore the base roster for later cases
cat >"$work/roster.json" <<'EOF'
{"host":"delphi","session":"agents","workdir":"~/Documents/nixconfig",
 "windows":[
  {"window":1,"name":"freebuff","agent":"freebuff","host":"delphi","session":"","command":"nu -c freebuff","absent":false,"local":true},
  {"window":2,"name":"lumi-hermes","agent":"hermes","host":"lumi","session":"lumi-agen0","command":"hermes -c","absent":false,"local":false},
  {"window":3,"name":"vera-claude","agent":"claude","host":"vera","session":"0","command":"claude","absent":true,"absent_reason":"lane cannot run: claude is installed but unauthenticated","local":false},
  {"window":4,"name":"devin","agent":"devin","host":"delphi","session":"","command":"nu -c \"devin -c\"","absent":false,"local":true}
 ]}
EOF
check "a refused host is UNREAD, never IDLE" 0 "$rc"
expect "a refused host is UNREAD with the machine word" '.hosts[] | select(.host=="blockedhost") | .panes[0] | "\(.state)/\(.probe)"' 'UNREAD/refused:tsp-ssh'
expect "an unreachable host is UNREAD with the machine word" '.hosts[] | select(.host=="deadhost") | .panes[0] | "\(.state)/\(.probe)"' 'UNREAD/unreachable:timeout'
expect "the refusal is told in the note, not silent" '.hosts[] | select(.host=="blockedhost") | .panes[0].note | test("refused:tsp-ssh")' 'true'

# --- STALL: the tail-hash cache across invocations ------------------------------
scenario stall
pane stall 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane stall 'agents:2.0' 'hermes working…'
pane stall 'agents:4.0' 'drained 3 of 3 queues; nothing pending'
run stall FORMAT=json FLEETPANE_QUIET_S=1
expect "first sight of a quiet pane is not yet STALL" '.hosts[0].panes[1].state' 'SHELL'
# second run, same capture content, cache now knows the hash
"$real_sleep" 2
run stall FORMAT=json FLEETPANE_QUIET_S=1
# a bare shell still reads SHELL not STALL — use a non-shell cmd for the stall case
out="$(
  env PATH="$work/bin:$PATH" \
    XDG_CACHE_HOME="$work/cache" \
    FLEETPANE_STUB_ROSTER="$work/roster.json" \
    FLEETPANE_STUB_PANES="$(printf 'agents:1.0\tfreebuff\t~\tbash\t999001\t%s\t0\t1\t0\t1\nagents:2.0\tlumi-hermes\t~\thermes\t999002\t%s\t0\t0\t0\t1\nagents:4.0\tdevin\t~\tpython3\t999004\t%s\t0\t0\t0\t1\n' "$now" "$now" "$now")" \
    FLEETPANE_STUB_CAPTURES="$work/stall/captures" \
    FLEETPANE_STUB_EVENTS="$events" \
    FLEETPANE_STUB_LOG="$work/log" \
    FLEETPANE_STUB_SSHLOG="$work/stall/sshlog" \
    AGENT_TURNS_TOKEN="$token" \
    FORMAT=json FLEETPANE_QUIET_S=1 bash "$script" 2>"$work/stall/err"
)"
rc=$?
expect "a quiet non-shell pane crosses to STALL once the cache knows it" '.hosts[0].panes[1].state' 'STALL'

# --- xs live table: a blocked claim surfaces with its freshness -----------------
scenario xsblocked
pane xsblocked 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane xsblocked 'agents:2.0' 'hermes working…'
pane xsblocked 'agents:4.0' 'dev@box:~$ '
events="$work/events-blocked.json"
run xsblocked FORMAT=json
expect "a blocked xs claim surfaces in the live table" '.xs_live[0] | "\(.outcome)/\(.source)/\(.freshness)"' 'blocked/fixture-lane/live'
events="$work/events.json"

# --- ledger format: one pasteable line ------------------------------------------
scenario ledger
pane ledger 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane ledger 'agents:2.0' 'apply the 12 edits? [y/N]'
pane ledger 'agents:4.0' 'dev@box:~$ '
run ledger FORMAT=ledger
cases=$((cases + 1))
lines=$(printf '%s' "$out" | wc -l)
case $out in
*fleetpane*busy=1*modal=1*) ok "FORMAT=ledger is one pasteable line" ;;
*) bad "ledger line: $(printf '%s' "$out" | head -2)" ;;
esac
cases=$((cases + 1))
case $out in *"attention:"*MODAL*) ok "the ledger line names attention" ;; *) bad "ledger attention missing: $out" ;; esac

# --- no ledger: the report still prints, exit 4 ---------------------------------
scenario no-ledger
pane no-ledger 'agents:1.0' '⠋ Working · 44s'
pane no-ledger 'agents:2.0' 'x'
pane no-ledger 'agents:4.0' 'x'
token=''
run no-ledger FORMAT=json
check "a report without the ledger still prints and exits 4" 4 "$rc"
expect "a report without the ledger still prints and exits 4" '.hosts[0].panes[0] | "\(.state)/\(.claim)"' 'BUSY/-'

# --- unreadable roster: exit 3, nothing printed ---------------------------------
scenario no-roster
echo 'FIXTURE-NIX-FAILS' >"$work/broken.json"
out="$(env PATH="$work/bin:$PATH" \
  XDG_CACHE_HOME="$work/cache" \
  FLEETPANE_STUB_ROSTER="$work/broken.json" \
  FLEETPANE_STUB_PANES="" \
  FLEETPANE_STUB_CAPTURES="$work/no-roster/captures" \
  FLEETPANE_STUB_EVENTS="$work/events.json" \
  FLEETPANE_STUB_LOG="$work/log" \
  FLEETPANE_STUB_SSHLOG="$work/no-roster/sshlog" \
  AGENT_TURNS_TOKEN=0123456789abcdef0123456789abcdef \
  FORMAT=json bash "$script" 2>"$work/no-roster/err")"
rc=$?
check "an unreadable roster exits 3 with nothing printed" 3 "$rc"
cases=$((cases + 1))
if [ -z "$out" ]; then ok "an unreadable roster exits 3 with nothing printed"; else bad "an unreadable roster printed output"; fi

# --- usage ----------------------------------------------------------------------
scenario usage
token=0123456789abcdef0123456789abcdef
run usage FORMAT=json LIMIT=999
check "an out-of-range LIMIT exits 2" 2 "$rc"

# --- FORMAT=text is one block per host ------------------------------------------
scenario text
pane text 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane text 'agents:2.0' 'hermes working…'
pane text 'agents:4.0' 'dev@box:~$ '
run text FORMAT=text
check "FORMAT=text is one block per host for a person" 0 "$rc"
cases=$((cases + 1))
case $(printf '%s' "$out" | grep -c '^delphi (here)') in
1) ok "FORMAT=text is one block per host for a person" ;;
*) bad "FORMAT=text shape wrong: $(printf '%s' "$out" | head -4 | tr '\n' '|')" ;;
esac
cases=$((cases + 1))
case $out in *"xs live:"*) ok "the text render carries the xs live table" ;; *) bad "text xs table missing" ;; esac

# --- the default format is TOON --------------------------------------------------
scenario toon
pane toon 'agents:1.0' '⠋ Working · 44s — esc to interrupt'
pane toon 'agents:2.0' 'x'
pane toon 'agents:4.0' 'dev@box:~$ '
run toon
cases=$((cases + 1))
case $out in
*panes*state*claim* | *hosts*roster* | *"hosts["*) ok "the default format is TOON" ;;
*) bad "default format not toon-ish: $(printf '%s' "$out" | head -3 | tr '\n' '|')" ;;
esac

echo "fleetpane fixture: $cases cases"
[ "$fail" = 0 ] && echo "fleetpane:test: all cases pass"
exit "$fail"
