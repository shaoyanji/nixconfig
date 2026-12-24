#!/usr/bin/env bash
# Regression fixture for scripts/task/fleetpane.sh — the one read-only call the
# steward runs instead of tmux → xs → git → per-pane tail.
#
# What it pins, each because it is a mistake on record or one keystroke away:
#   * `Working · 44s` is BUSY. free-pi's live timer was the marker whose absence
#     made a working pane read UNKNOWN (2026-12-05); the vocabulary is shared
#     with pane-watch.sh, so this case protects both.
#   * a checkout that is not a git repo is `not-a-checkout`, never a blank
#     ahead/behind that reads as an unanswerable distance.
#   * a pane whose tail stops changing is STALL only after the threshold, and
#     only across invocations (the tail-hash cache is the input that makes it
#     true; a single snapshot cannot know).
#   * the remote path is exercised through a stub ssh that runs the real probe
#     body locally, so a refactor that breaks the payload breaks this test.
#   * a refused host and an unreachable host are different words, and only the
#     unreachable one is attention (a standing ACL refusal would pin exit 1).
#   * a pane line never carries a credential shape: the redactor is asserted on
#     a capture that contains a bearer token and an sk- key.
#   * the roster is a declaration, not evidence: a declared window that matches
#     an observed pane takes its state, one that is not open reads MISSING, an
#     absent lane keeps its recorded reason, and a block belonging to another
#     host reads UNREAD — the same four words main's fleetpane uses.
#
# Every external tool is stubbed on PATH (tmux, ssh, os, tailscale, sudo,
# sleep) and HOME/XDG_CACHE_HOME point at a temp dir, so the fixture touches no
# live pane, no host and no network. `os xs live` answers from a canned envelope,
# which is the same JSON the Go client reads from the shim.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/fleetpane.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }
command -v jq >/dev/null || { echo "fixture: jq is required" >&2; exit 2; }

expected="a free-pi working timer reads BUSY
a y/N prompt reads MODAL
a devin permission footer reads MODAL
an untouched shell reads SHELL
a quiet pane crosses to STALL on the next run
a static pane on a busy pid reads IDLE, not BUSY
a pane that printed on a busy pid reads BUSY
a checkout without .git reads not-a-checkout
a clean checkout reports 0/0 and its sha
a blocked xs claim is attention with its source
a refused host is left out of attention
a host that cannot be reached is attention
a pane line never carries a credential shape
a declared pane that matches an observed one takes its state
a declared pane that is not open reads MISSING
a roster-absent lane reads ABSENT with its reason
a block from another host reads UNREAD
the roster joins a pane to its agent's newest turn
a declared observed pane is not counted undeclared
the xs block reads the Go envelope, not curl
the xs read needs no token preflight
a missing bearer is reported as no-token
discovery reads the tailnet peer list without ssh"

fail=0
cases=0
ran=()
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# a live spinner for the cpu cases: /proc/<pid>/stat ticks really advance for a
# real process, so the cpu column is measured, not fabricated. The fixture's own
# child is the only pid it may read — the probe's pids sit above pid_max so a
# stranger's CPU is never sampled (2026-12-08).
yes >/dev/null 2>&1 &
spinner_pid=$!
trap 'kill '"$spinner_pid"' 2>/dev/null; rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/home" "$work/cache" "$work/captures" "$work/nogit"
export HOME="$work/home"
export XDG_CACHE_HOME="$work/cache"
export XDG_STATE_HOME="$work/state"
unset AGENT_TURNS_TOKEN AGENT_TURNS_TOKEN_FILE FLEETPANE_TAILSCALE FLEETPANE_SSH TMUX TMUX_TMPDIR FLEETPANE_STATE_DIR FLEETPANE_WORKDIR FLEETPANE_QUIET_S

# --- stubs --------------------------------------------------------------------
cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  -L) shift 2 ;;   # a named server changes nothing for the stub
esac
case "${1:-}" in
  list-panes) printf '%s\n' "${FP_TARGETS:-}" ;;
  capture-pane)
    target=""
    while [ $# -gt 0 ]; do
      case "$1" in -t) target="$2"; shift 2 ;; *) shift ;; esac
    done
    [ -f "$FP_CAPTURES/$target" ] && cat "$FP_CAPTURES/$target"
    ;;
  list-windows) printf '%s\n' "${FP_TARGETS:-}" ;;
esac
exit 0
STUB
cat >"$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat >"$work/bin/pgrep" <<'STUB'
#!/usr/bin/env bash
# The probe finds the pane's deepest descendant and its CPU ticks by walking the
# process table. A fixture must not: `pgrep -P` read EVERY live process, and the
# probe's budget is real — inside a checks:quick sweep the host carries hundreds
# of tasks, the probe was killed at 18 s, and all three pane states read null
# with the host row saying unreachable:timeout (2026-12-07). No children means
# the tail text alone decides the state, which is what these cases pin.
exit 1
STUB
cat >"$work/bin/sudo" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ] && [ "${1#-}" != "$1" ]; do shift; done
exec "$@"
STUB
cat >"$work/bin/nix" <<'STUB'
#!/usr/bin/env bash
# only `eval --json .#inventory.panes` is asked for
[ -n "${FP_ROSTER:-}" ] || exit 1
cat "$FP_ROSTER"
STUB
cat >"$work/bin/tailscale" <<'STUB'
#!/usr/bin/env bash
# only `status --json` is asked for; the peers are the two stub hosts
cat "${FP_PEERS:?}"
STUB
cat >"$work/bin/os" <<'STUB'
#!/usr/bin/env bash
# only `os xs live --format json --with-agents` is asked for. The log records
# whether the script handed the client a token; the xs read must not preflight
# one itself.
printf 'token=%s %s\n' "${AGENT_TURNS_TOKEN:+set}" "$*" >>"${FP_XS_LOG:?}"
case "$*" in
  *"xs live"*)
    case "${FP_XS_MODE:-ok}" in
      no-token)
        echo 'os xs: no bearer token: set AGENT_TURNS_TOKEN or write ~/.config/agent-turns/token' >&2
        exit 2 ;;
      fail) exit 2 ;;
    esac
    cat "${FP_XS_LIVE:?}" ;;
  *) exit 7 ;;
esac
STUB
cat >"$work/bin/ssh" <<'STUB'
#!/usr/bin/env bash
last=""; prev=""
for a in "$@"; do prev="$last"; last="$a"; done
printf 'ssh %s :: %s\n' "$prev" "$last" >>"${FP_SSH_LOG:?}"
case "$prev" in
  blockedhost)
    # tailscale's own words, as vera receives them
    echo 'tailnet: tailnet policy does not permit you to SSH to this node' >&2
    exit 255 ;;
  deadhost)
    echo "ssh: connect to host $prev port 22: Connection timed out" >&2
    exit 255 ;;
esac
# every other host runs the real probe body against the stubbed tmux
exec bash -c "$last"
STUB
chmod +x "$work/bin"/*

# --- fixtures ----------------------------------------------------------------
cat >"$work/captures/agents:1.0" <<'CAP'
─ Working · 44s ────────────────────
  Type to steer while it works
CAP
cat >"$work/captures/agents:2.0" <<'CAP'
Apply 12 edits to hosts/lumi? [y/N]
CAP
cat >"$work/captures/agents:3.0" <<'CAP'
dev@box:~$
CAP
cat >"$work/captures/agents:4.0" <<'CAP'
drained 3 of 3 queues; nothing pending
Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJ
sk-proj-QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ
CAP
cat >"$work/captures/agents:5.0" <<'CAP'
❭ Describe a task or paste a diff
SWE-2.1 Medium · bypass                                    ctrl+o to expand edits
CAP
cat >"$work/captures/agents:6.0" <<'CAP'
❭ Allow       ← ◼◼◼◼ → Once     Exec(task)
  Bypass mode
  Deny
↑↓ select · ←→ 1-4 scope · e edit · ↵ confirm · esc cancel
CAP

# the pids are above Linux's ceiling `pid_max` (4194304), so /proc/<pid> is
# never a live process — a pane pid that happens to exist would let the probe
# sample a stranger's CPU ticks.
targets() {
  printf 'agents:1.0\tfreebuff\t~> freebuff\tbash\t4194305\t%s\t0\t1\t0\t1\n' "$now"
  printf 'agents:2.0\tdevin\t~> devin\tbash\t4194306\t%s\t0\t0\t0\t1\n' "$now"
  printf 'agents:3.0\tshell\t~\tbash\tbash\t4194307\t%s\t0\t0\t0\t1\n' "$now"
  printf 'agents:4.0\tidle\t~> idle\tpython3\t4194308\t%s\t0\t0\t0\t1\n' "$now"
  # a real spinner pid: the cpu column is measured from its advancing ticks
  printf 'agents:5.0\tspinner\t~> spinner\tpython3\t%s\t%s\t0\t0\t0\t1\n' "$spinner_pid" "$now"
  # devin's tool-permission selector (agents:2.1, 2026-12-24)
  printf 'agents:6.0\tdevin\t~> devin\tbash\t4194309\t%s\t0\t0\t0\t1\n' "$now"
}
now=$(date +%s)
export FP_TARGETS; FP_TARGETS=$(targets)
export FP_CAPTURES="$work/captures"
export FP_SSH_LOG="$work/ssh-log"

cat >"$work/peers.json" <<'JSON'
{"Self":{"HostName":"vera","OS":"linux"},
 "Peer":{"p1":{"HostName":"okhost","OS":"linux","Online":true},
         "p2":{"HostName":"blockedhost","OS":"linux","Online":true}}}
JSON
export FP_PEERS="$work/peers.json"

cat >"$work/xs-live.json" <<'JSON'
{"count":1,"scanned":1,"truncated":false,
 "live":[{"subject":"nixconfig:fixture-lane","stale":false,"turn":
   {"id":"364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111","ts":"2026-12-05T14:00:00Z",
    "source":"fixture-lane","kind":"turn","subject":"nixconfig:fixture-lane",
    "action":"claim: fixture","rationale":"fixture","base_commit":null,"branch":null,
    "files_changed":[],"commits":[],"claims":["inventory.toml"],
    "outcome":"blocked: waiting on a decision"}}],
 "agents":[{"id":"364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111","ts":"2026-12-05T14:00:00Z",
   "source":"fixture-lane","kind":"turn","subject":"nixconfig:fixture-lane",
   "action":"claim: fixture","rationale":"fixture","base_commit":null,"branch":null,
   "files_changed":[],"commits":[],"claims":["inventory.toml"],
   "outcome":"blocked: waiting on a decision"}]}
JSON
export FP_XS_LIVE="$work/xs-live.json"
export FP_XS_LOG="$work/xs-log"

# a real repo (clean, ahead 0 behind 0) and a directory that is not one
git init -q "$work/origin" --bare
git clone -q "$work/origin" "$work/repo"
(
  cd "$work/repo" || exit 1
  git config user.email fixture@example.invalid
  git config user.name fixture
  printf 'x\n' >fleetpane-fixture
  git add fleetpane-fixture
  git commit -qm 'fixture'
  git push -q -u origin HEAD 2>/dev/null
)

# --- run ----------------------------------------------------------------------
run() { # label [args...]
  local label=$1; shift
  : >"$FP_SSH_LOG"
  out="$(PATH="$work/bin:$PATH" FP_TARGETS="$FP_TARGETS" FP_CAPTURES="$FP_CAPTURES" \
    bash "$script" --no-color --no-health "$@" 2>"$work/err")"
  rc=$?
  last_label=$label
}
run_json() { # label [args...]
  run "$1" --json "${@:2}"
  json=$out
}
check() { # label jq-expr want
  cases=$((cases + 1))
  ran+=("$1")
  local got
  got=$(jq -r "$2" <<<"$json" 2>/dev/null)
  if [ "$got" = "$3" ]; then ok "$1"; else bad "$1: got '$got' want '$3'"; fi
}

run main --local-only --repo "$work/repo" --json
json=$out
[ -n "$json" ] || { echo "fixture: fleetpane produced no output: $(cat "$work/err")" >&2; exit 2; }
# A probe that was killed for time leaves no panes, which every pane case reads
# as a null state — three misleading failures instead of the one real cause.
if [ "$(jq -r '.panes|length' <<<"$json")" = 0 ]; then
  echo "fixture: the local probe returned no panes: $(jq -rc '[.hosts[]|"\(.via) \(.status)"]|join(",")' <<<"$json") (stderr: $(cat "$work/err"))" >&2
  exit 2
fi
check "a free-pi working timer reads BUSY" \
  '[.panes[]|select(.lane=="agents:1.0")|.state]|first' BUSY
check "a y/N prompt reads MODAL" \
  '[.panes[]|select(.lane=="agents:2.0")|.state]|first' MODAL
check "a devin permission footer reads MODAL" \
  '[.panes[]|select(.lane=="agents:6.0")|.state]|first' MODAL
check "an untouched shell reads SHELL" \
  '[.panes[]|select(.lane=="agents:3.0")|.state]|first' SHELL
check "a clean checkout reports 0/0 and its sha" \
  '[.git[]|select(.path|endswith("repo"))|"\(.flag) \(.ahead)/\(.behind) \(.dirty)"]|first' \
  "ok 0/0 0"
check "a blocked xs claim is attention with its source" \
  '.xs.live[0]|"\(.outcome) \(.source)"' "blocked fixture-lane"
check "a pane line never carries a credential shape" \
  '[.panes[].last|select(test("sk-|Bearer [A-Za-z0-9]{10}"))]|length' 0
cases=$((cases + 1)); ran+=("the xs block reads the Go envelope, not curl")
if grep -q 'xs live --format json --with-agents --stale-min 45' "$FP_XS_LOG"; then
  ok "the xs block reads the Go envelope, not curl"
else bad "the xs block reads the Go envelope, not curl: $(tr '\n' '|' <"$FP_XS_LOG")"; fi
cases=$((cases + 1)); ran+=("the xs read needs no token preflight")
if grep -q '^token= xs live' "$FP_XS_LOG"; then
  ok "the xs read needs no token preflight"
else bad "the xs read needs no token preflight: $(tr '\n' '|' <"$FP_XS_LOG")"; fi

FP_XS_MODE=no-token run_json notoken --local-only --repo "$work/repo"
check "a missing bearer is reported as no-token" '.xs.state' "unavailable:no-token"
unset FP_XS_MODE

# the same cache, a second run: the idle pane has not printed for real seconds
sleep 2
run stall --local-only --repo "$work/repo" --quiet-min 1 --json
FLEETPANE_QUIET_S=1 run stall2 --local-only --repo "$work/repo" --json
json=$out
check "a quiet pane crosses to STALL on the next run" \
  '[.panes[]|select(.lane=="agents:4.0")|.state]|first' STALL

# cpu alone must not say BUSY: three idle composers measured 1.7–3.3% at 02:16
# (an idle TUI's render cost) and read BUSY until the cpu branch also required
# the tail to have moved. A default-threshold run: the stall run above would
# read the same pane STALL for its 1 s quiet boundary, not for cpu.
run_json spinner-static --local-only --repo "$work/repo"
check "a static pane on a busy pid reads IDLE, not BUSY" \
  '[.panes[]|select(.lane=="agents:5.0")|.state]|first' IDLE
printf 'applied edit 3 of 9 to modules/fleetpane-fixture.nix\n' >"$work/captures/agents:5.0"
run_json spinner-moved --local-only --repo "$work/repo"
check "a pane that printed on a busy pid reads BUSY" \
  '[.panes[]|select(.lane=="agents:5.0")|.state]|first' BUSY

# remote path through the stub ssh: the probe body runs, the verdict is explicit
run_json remote --hosts okhost --workdir "$work/nogit:$work/missing" --repo "$work/repo"
check "a checkout without .git reads not-a-checkout" \
  '[.git[]|select(.host=="okhost")|.flag]|first' not-a-checkout

run refused --hosts blockedhost --repo "$work/repo"
cases=$((cases + 1)); ran+=("a refused host is left out of attention")
if grep -q 'refused:tsp-ssh' <<<"$out" && ! grep -q '! HOST blockedhost' <<<"$out"; then
  ok "a refused host is left out of attention"
else bad "a refused host is left out of attention: $(tr '\n' '|' <<<"$out")"; fi
run_json dead --hosts deadhost --repo "$work/repo"
check "a host that cannot be reached is attention" \
  '[.hosts[]|select(.host=="deadhost")|.status]|first' unreachable:timeout
if [ "$rc" -eq 1 ]; then cases=$((cases+1)); ran+=("a host that cannot be reached is attention"); ok "an unreachable host exits 1"
else bad "an unreachable host exits 1: exit $rc"; fi

run discover --repo "$work/repo"
cases=$((cases + 1)); ran+=("discovery reads the tailnet peer list without ssh")
if grep -q '^ssh ' "$FP_SSH_LOG" && grep -q 'okhost' <<<"$out" && grep -q 'blockedhost' <<<"$out"; then
  ok "discovery reads the tailnet peer list without ssh"
else bad "discovery reads the tailnet peer list without ssh: $(tr '\n' '|' <"$FP_SSH_LOG")"; fi

# --- roster: declaration joined to observation --------------------------------
me=$(hostname -s)
jq -n --arg me "$me" '[
  {host:$me, session:"agents", windows:[
    {window:1, name:"busy-lane", agent:"y", absent:false, absent_reason:"", host:$me},
    {window:7, name:"gone-lane", agent:"", absent:false, absent_reason:"", host:$me},
    {window:3, name:"agy", agent:"agy", absent:true,
     absent_reason:"individual quota exhausted", host:$me}
  ]},
  {host:"fixture-remote", session:"agents", windows:[
    {window:1, name:"freebuff", agent:"fixture-lane", absent:false, absent_reason:"", host:"fixture-remote"}
  ]}
]' >"$work/roster.json"
export FP_ROSTER="$work/roster.json"
run_json roster --local-only --repo "$work/repo"
check "a declared pane that matches an observed one takes its state" \
  '[.roster.rows[]|select(.name=="busy-lane")|.state]|first' BUSY
check "a declared pane that is not open reads MISSING" \
  '[.roster.rows[]|select(.name=="gone-lane")|.state]|first' MISSING
check "a roster-absent lane reads ABSENT with its reason" \
  '[.roster.rows[]|select(.name=="agy")|"\(.state) \(.note)"]|first' "ABSENT individual quota exhausted"
check "a block from another host reads UNREAD" \
  '[.roster.rows[]|select(.control=="fixture-remote")|.state]|first' UNREAD
check "the roster joins a pane to its agent's newest turn" \
  '[.roster.rows[]|select(.agent=="fixture-lane")|.newest]|first' "14:00 blocked"
run roster-table --local-only --repo "$work/repo"
cases=$((cases + 1)); ran+=("a declared observed pane is not counted undeclared")
if grep -q 'undeclared 4' <<<"$out"; then
  ok "a declared observed pane is not counted undeclared"
else bad "a declared observed pane is not counted undeclared: $(grep 'ROSTER\|undeclared' <<<"$out" | tr '\n' '|')"; fi
unset FP_ROSTER

# --- coverage both ways: a case that stopped running fails here ----------------
for want in $expected; do :; done
missing=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  found=0
  for r in "${ran[@]}"; do [ "$r" = "$line" ] && found=1 && break; done
  [ "$found" = 1 ] || { bad "case not run: $line"; missing=1; }
done <<<"$expected"
[ "$missing" = 0 ] && { cases=$((cases+1)); ok "every declared case ran"; }

echo "fleetpane fixture: $cases cases"
[ "$fail" = 0 ] && { echo "fixture: PASS"; exit 0; }
echo "fixture: FAIL"
exit 1
