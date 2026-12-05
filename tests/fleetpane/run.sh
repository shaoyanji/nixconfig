#!/usr/bin/env bash
# Regression fixture for scripts/task/fleetpane.sh — the fleet's agent panes on
# one screen, joined from the roster, pane-watch and the xs log.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   * the roster is the fleet: only its windows are printed, one block per host
#     in roster window order, and a host block carries its own state counts;
#   * a pane on another host is UNREAD, never IDLE — its witness is its own
#     tmux server, and a capture from here is the ssh this script does not make;
#   * an `absent` window is ABSENT with its recorded reason and no claim, and a
#     LOCAL window the tmux server does not carry is MISSING — declared, not
#     open, which is not IDLE;
#   * the join is the pane's AGENT, never its window name: the claim and the
#     turn come from the turn's SOURCE, and the newest entry per subject
#     decides what is live, so a done turn closes a claim and a newer done
#     turn over an older in_progress reads closed;
#   * an agent with no live claim reads `-` and no turn reads `-`;
#   * a report without the ledger still prints and exits 4, an unreadable
#     roster exits 3 with nothing printed, and bad input exits 2.
#
# nix, tmux, curl, sops and sleep are stubbed on PATH, so no live session is
# read and no request leaves the machine.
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

expected="two hosts are printed in roster window order
a pane on another host is UNREAD, never IDLE
an absent window is ABSENT with its reason and no claim
a local window the server does not carry is MISSING
a pane joins its agent, not its window name
the newest entry per subject decides what is live
an agent with no live claim reads -
an agent with no turn reads -
a report without the ledger still prints and exits 4
an unreadable roster exits 3 with nothing printed
a ledger beyond the argv limit still renders
an out-of-range LIMIT exits 2
FORMAT=text is one block per host for a person
the default format is TOON"

fail=0
cases=0
ran=()
ok() { echo "ok   $*"; }
bad() {
  echo "FAIL $*"
  fail=1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat >"$work/bin/nix" <<'STUB'
#!/usr/bin/env bash
cat "${FLEETPANE_STUB_ROSTER:?}"
case $(cat "${FLEETPANE_STUB_ROSTER:?}") in
*'FIXTURE-NIX-FAILS'*) exit 1 ;;
esac
STUB
chmod +x "$work/bin/nix"

cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
list-windows) printf '%s\n' "${FLEETPANE_STUB_TARGETS:-}" ;;
capture-pane)
  target=""
  while [ $# -gt 0 ]; do
    case "$1" in -t) target="$2"; shift 2 ;; *) shift ;; esac
  done
  count_file="$FLEETPANE_STUB_CAPTURES/$target.count"
  n=0
  [ -f "$count_file" ] && n=$(cat "$count_file")
  n=$((n + 1))
  printf '%s' "$n" >"$count_file"
  if [ -f "$FLEETPANE_STUB_CAPTURES/$target.$n" ]; then
    cat "$FLEETPANE_STUB_CAPTURES/$target.$n"
  elif [ -f "$FLEETPANE_STUB_CAPTURES/$target" ]; then
    cat "$FLEETPANE_STUB_CAPTURES/$target"
  fi
  ;;
esac
exit 0
STUB
chmod +x "$work/bin/tmux"

cat >"$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >>"${FLEETPANE_STUB_LOG:?}"
cat "${FLEETPANE_STUB_EVENTS:?}"
STUB
chmod +x "$work/bin/curl"

cat >"$work/bin/sops" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$work/bin/sops"

cat >"$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$work/bin/sleep"

# The roster: delphi carries freebuff (BUSY) and devin (IDLE), lumi carries
# hermes, and vera's claude window is recorded absent. Window order is the
# roster's order, not the hosts' names.
cat >"$work/roster.json" <<'EOF'
{"host":"delphi","session":"agents","workdir":"~/Documents/nixconfig",
 "windows":[
  {"window":1,"name":"freebuff","agent":"freebuff","host":"delphi","session":"","command":"nu -c freebuff","absent":false,"local":true},
  {"window":2,"name":"lumi-hermes","agent":"hermes","host":"lumi","session":"lumi-agen0","command":"hermes -c","absent":false,"local":false},
  {"window":3,"name":"vera-claude","agent":"claude","host":"vera","session":"0","command":"claude","absent":true,"absent_reason":"lane cannot run: claude is installed but unauthenticated","local":false},
  {"window":4,"name":"devin","agent":"devin","host":"delphi","session":"","command":"nu -c \"devin -c\"","absent":false,"local":true}
 ]}
EOF

# The ledger: freebuff holds a live claim and posted it 15:50, devin's newest
# turn is a done at 15:32, claude has a newer done at 15:20 over an older
# in_progress at 14:00, and hermes is live but its pane is on another host.
cat >"$work/events.json" <<'EOF'
{"count":5,"scanned":5,"truncated":false,"events":[
 {"ts":"2026-12-05T15:50:00Z","source":"freebuff","subject":"nixconfig:freebuff-lane-1205","action":"claim: the next lane","outcome":"in_progress","claims":["scripts/task"],"files_changed":[]},
 {"ts":"2026-12-05T15:32:00Z","source":"devin","subject":"nixconfig:delphi-usefulness-1205","action":"landed: the cache decision","outcome":"done","claims":["hosts/delphi"],"files_changed":[]},
 {"ts":"2026-12-05T15:20:00Z","source":"claude","subject":"nixconfig:claude-lane-1205","action":"landed: the survey","outcome":"done","claims":["docs"],"files_changed":[]},
 {"ts":"2026-12-05T14:40:00Z","source":"hermes","subject":"nixconfig:hermes-lane-1205","action":"claim: the route","outcome":"in_progress","claims":["docs"],"files_changed":[]},
 {"ts":"2026-12-05T14:00:00Z","source":"claude","subject":"nixconfig:claude-lane-1205","action":"claim: the survey","outcome":"in_progress","claims":["docs"],"files_changed":[]}
]}
EOF

scenario() { # name targets...
  mkdir -p "$work/$1/captures"
  : >"$work/$1/targets"
  shift
}
target() { printf '%s\n' "$2" >>"$work/$1/targets"; }
pane() { printf '%s\n' "$3" >"$work/$1/captures/$2"; }

# The token and the ledger file are plain variables, not a prefix on the call:
# a `VAR=… run` assignment is not what the function reads, and a case then
# silently inherits the previous one's ledger.
token=0123456789abcdef0123456789abcdef
events="$work/events.json"

run() { # scenario [env...]
  local name="$1"
  shift
  : >"$work/log"
  rm -f "$work/$name/captures"/*.count
  out="$(
    env "$@" PATH="$work/bin:$PATH" \
      FLEETPANE_STUB_ROSTER="$work/roster.json" \
      FLEETPANE_STUB_TARGETS="$(cat "$work/$name/targets")" \
      FLEETPANE_STUB_CAPTURES="$work/$name/captures" \
      FLEETPANE_STUB_EVENTS="$events" \
      FLEETPANE_STUB_LOG="$work/log" \
      AGENT_TURNS_TOKEN="$token" \
      bash "$script" 2>"$work/$name/err"
  )"
  rc=$?
}

expect() { # label jq-filter want
  cases=$((cases + 1))
  ran+=("$1")
  got=$(printf '%s' "$out" | jq -r "$2" 2>/dev/null)
  if [ "$got" = "$3" ]; then ok "$1"; else bad "$1: got '$got' want '$3'"; fi
}
expect_rc() { # label want
  cases=$((cases + 1))
  ran+=("$1")
  if [ "$rc" = "$2" ]; then ok "$1"; else bad "$1: exit $rc, want $2 — $(cat "$work/err" 2>/dev/null)"; fi
}

# --- two hosts, in roster order ----------------------------------------------
scenario two-hosts
target two-hosts 'agents:1.0|bash'
target two-hosts 'agents:4.0|bash'
pane two-hosts 'agents:1.0' '  Add to the current task'
pane two-hosts 'agents:4.0' '⠋ working... 12s  ■ Esc'
pane two-hosts 'agents:4.0.2' '⠋ working... 13s  ■ Esc'
run two-hosts FORMAT=json
expect_rc "two hosts are printed in roster window order" 0
expect "two hosts are printed in roster window order" '[.hosts[].host] | join(",")' 'delphi,lumi,vera'
expect "two hosts are printed in roster window order" '[.hosts[] | .panes | length] | join(",")' '2,1,1'
expect "two hosts are printed in roster window order" '.hosts[0] | "\(.busy)/\(.idle)/\(.unread)/\(.absent)"' '1/1/0/0'
expect "a pane on another host is UNREAD, never IDLE" '.hosts[1].panes[0].state' 'UNREAD'
expect "a pane on another host is UNREAD, never IDLE" '.hosts[1].panes[0].claim' 'nixconfig:hermes-lane-1205'
expect "an absent window is ABSENT with its reason and no claim" '.hosts[2].panes[0].state' 'ABSENT'
expect "an absent window is ABSENT with its reason and no claim" '.hosts[2].panes[0].claim' '-'
expect "an absent window is ABSENT with its reason and no claim" '.hosts[2].panes[0].note | test("unauthenticated")' 'true'
expect "a pane joins its agent, not its window name" '.hosts[0].panes[0] | "\(.agent)/\(.claim)/\(.turn)"' 'freebuff/nixconfig:freebuff-lane-1205/15:50 in_progress'
expect "the newest entry per subject decides what is live" '.hosts[0].panes[1] | "\(.state)/\(.claim)/\(.turn)"' 'BUSY/-/15:32 done'

# --- MISSING: a local window the server does not carry -----------------------
scenario missing
target missing 'agents:1.0|bash'
pane missing 'agents:1.0' '  Add to the current task'
run missing FORMAT=json
expect_rc "a local window the server does not carry is MISSING" 0
expect "a local window the server does not carry is MISSING" '.hosts[0] | "\(.panes[1].state)/\(.missing)"' 'MISSING/1'
expect "a local window the server does not carry is MISSING" '.hosts[0].panes[1].note | test("not open")' 'true'

# --- no ledger: the report still prints, exit 4 -------------------------------
scenario no-ledger
target no-ledger 'agents:1.0|bash'
pane no-ledger 'agents:1.0' '  Add to the current task'
token=''
run no-ledger FORMAT=json
expect_rc "a report without the ledger still prints and exits 4" 4
expect "a report without the ledger still prints and exits 4" '.hosts[0].panes[0] | "\(.state)/\(.claim)/\(.turn)"' 'IDLE/-/-'

# --- no turn for an agent ----------------------------------------------------
scenario no-turn
target no-turn 'agents:1.0|bash'
target no-turn 'agents:4.0|bash'
pane no-turn 'agents:1.0' '  Add to the current task'
pane no-turn 'agents:4.0' '  Add to the current task'
cat >"$work/only-freebuff.json" <<'EOF'
{"count":1,"scanned":1,"truncated":false,"events":[
 {"ts":"2026-12-05T15:50:00Z","source":"freebuff","subject":"nixconfig:freebuff-lane-1205","action":"claim: the next lane","outcome":"in_progress","claims":["scripts/task"],"files_changed":[]}
]}
EOF
token=0123456789abcdef0123456789abcdef
events="$work/only-freebuff.json"
run no-turn FORMAT=json
expect_rc "an agent with no turn reads -" 0
expect "an agent with no live claim reads -" '.hosts[0].panes[0].claim' 'nixconfig:freebuff-lane-1205'
expect "an agent with no turn reads -" '.hosts[0].panes[1] | "\(.claim)/\(.turn)"' '-/-'

# --- an unreadable roster: exit 3, nothing printed ---------------------------
scenario no-roster
cat >"$work/broken.json" <<'EOF'
FIXTURE-NIX-FAILS
EOF
: >"$work/log"
out="$(env PATH="$work/bin:$PATH" \
  FLEETPANE_STUB_ROSTER="$work/broken.json" \
  FLEETPANE_STUB_TARGETS="" \
  FLEETPANE_STUB_CAPTURES="$work/no-roster/captures" \
  FLEETPANE_STUB_EVENTS="$work/events.json" \
  FLEETPANE_STUB_LOG="$work/log" \
  AGENT_TURNS_TOKEN=0123456789abcdef0123456789abcdef \
  FORMAT=json bash "$script" 2>"$work/no-roster/err")"
rc=$?
expect_rc "an unreadable roster exits 3 with nothing printed" 3
cases=$((cases + 1))
ran+=("an unreadable roster exits 3 with nothing printed")
if [ -z "$out" ]; then ok "an unreadable roster exits 3 with nothing printed"; else bad "an unreadable roster printed '$out'"; fi

# --- a ledger too big for argv: beyond 128 KiB a single --argjson argument ---
# is E2BIG no matter how wide ARG_MAX is, so the join dies with Argument list
# too long. The blobs go to jq as files, and this case pins that they do.
scenario big-ledger
target big-ledger 'agents:1.0|bash'
pane big-ledger 'agents:1.0' '  Add to the current task'
jq -nc '{count:1,scanned:1,truncated:false,events:[range(2000) |
  {ts:"2026-12-05T15:50:00Z",source:"freebuff",
   subject:"nixconfig:freebuff-lane-1205",
   action:("claim: " + "x" * 200),outcome:"in_progress",claims:[],files_changed:[]}]}' \
  >"$work/big-events.json"
[ "$(wc -c <"$work/big-events.json")" -gt 131072 ] || {
  echo "fixture: big-events.json is not beyond the argv limit" >&2; exit 2; }
events="$work/big-events.json"
run big-ledger FORMAT=json
expect_rc "a ledger beyond the argv limit still renders" 0
expect "a ledger beyond the argv limit still renders" '.hosts[0].panes[0].claim' 'nixconfig:freebuff-lane-1205'
events="$work/events.json"
token=0123456789abcdef0123456789abcdef

# --- usage -------------------------------------------------------------------
scenario usage
run usage FORMAT=json LIMIT=999
expect_rc "an out-of-range LIMIT exits 2" 2

# --- FORMAT=text -------------------------------------------------------------
scenario text
target text 'agents:1.0|bash'
target text 'agents:4.0|bash'
pane text 'agents:1.0' '  Add to the current task'
pane text 'agents:4.0' '⠋ working... 12s  ■ Esc'
pane text 'agents:4.0.2' '⠋ working... 13s  ■ Esc'
run text FORMAT=text
expect_rc "FORMAT=text is one block per host for a person" 0
cases=$((cases + 1))
ran+=("FORMAT=text is one block per host for a person")
case $(printf '%s' "$out" | grep -c '^delphi (here)') in
1) ok "FORMAT=text is one block per host for a person" ;;
*) bad "FORMAT=text: $(printf '%s' "$out" | head -5 | tr '\n' '|')" ;;
esac

# --- the default is TOON -----------------------------------------------------
scenario toon
target toon 'agents:1.0|bash'
pane toon 'agents:1.0' '  Add to the current task'
run toon
expect_rc "the default format is TOON" 0
cases=$((cases + 1))
ran+=("the default format is TOON")
case $out in
*'hosts['*) ok "the default format is TOON" ;;
*) bad "the default format is TOON: $(printf '%s' "$out" | head -3 | tr '\n' '|')" ;;
esac

# --- coverage, both ways -----------------------------------------------------
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$expected" || bad "unlisted case: ${name}"
done < <(printf '%s\n' "${ran[@]}" | sort -u)
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$(printf '%s\n' "${ran[@]}")" || bad "case never ran: $name"
done <<<"$expected"

echo "fleetpane fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
