#!/usr/bin/env bash
# Regression fixture for scripts/a2a-worker/a2a_worker.py, launch.sh, report.sh and
# install.sh. The real worker runs on an ephemeral loopback port against a temp
# git repo with a real `git worktree`; tmux and the xs poster are stubs on PATH.
#
# Pins: the card is public and advertises one skill; a bad or missing bearer is
# 401; a wrong A2A-Version and unknown methods are refused; an envelope without a
# REQUIREMENTS LOCK, an unknown repo and a path-traversal base or lane are
# refused; a valid envelope is acked fast, cuts the worktree and branch and posts
# one in_progress claim; a duplicate subject (also after a restart) returns the
# same ack with no second worktree and no second claim; shell metacharacters in
# the brief never run; the real probe passes dedupe and separation against it.
#
# No sleeping or polling: the server prints one readiness line, read with a
# bounded `read -t`. Every curl carries --max-time.
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
dir="$repo/scripts/a2a-worker"
for f in a2a_worker.py launch.sh report.sh install.sh; do
  [ -f "$dir/$f" ] || { echo "fixture: $dir/$f missing" >&2; exit 2; }
done
for t in curl jq python3 git timeout; do
  command -v "$t" >/dev/null || { echo "fixture: $t not on PATH" >&2; exit 2; }
done

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
check() { # check <desc> <command...>
  local d=$1
  shift
  if "$@"; then ok "$d"; else bad "$d"; fi
}

work="$(mktemp -d)"
SRV_PID=""
cleanup() {
  [ -z "$SRV_PID" ] || kill "$SRV_PID" 2>/dev/null
  rm -rf "$work" /tmp/a2a-worker-pwn-marker
}
trap cleanup EXIT

mkdir -p "$work/bin" "$work/state"
TMUX_STUB_LOG="$work/tmux.log"
XS_STUB_LOG="$work/xs.log"
: >"$TMUX_STUB_LOG"
: >"$XS_STUB_LOG"
cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$(dirname "$0")/../tmux.log"
[ "${1:-}" = has-session ] && exit 1
exit 0
STUB
cat >"$work/bin/xs-stub" <<'STUB'
#!/usr/bin/env bash
echo "SUBJECT=$SUBJECT OUTCOME=$OUTCOME SOURCE=$SOURCE BRANCH=${BRANCH:-}" >>"$(dirname "$0")/../xs.log"
STUB
chmod +x "$work/bin/tmux" "$work/bin/xs-stub"

# A real repo with one commit on branch main.
src="$work/src"
git init -q -b main "$src"
git -C "$src" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init

TOKEN="fixture-token-$$"
BAD="not-$TOKEN"

start_server() {
  coproc SRV {
    env -i PATH="$work/bin:$PATH" HOME="$work" A2A_PORT=0 A2A_AGENT_NAME=fixture-worker \
      A2A_WORKER_TOKENS="probe:$TOKEN" A2A_WORKER_REPOS="proj=$src" A2A_WORKER_STATE="$work/state" \
      A2A_WORKER_XS_CMD="$work/bin/xs-stub" AGENT_TURNS_TOKEN=xs-placeholder A2A_WORKER_DELIVER_DETACH=0 \
      A2A_WORKER_BOOT_WAIT=0 A2A_WORKER_AGENT_CMD="sleep 1" \
      python3 "$dir/a2a_worker.py" 2>>"$work/server.err"
  }
  local line
  if ! read -r -t 10 -u "${SRV[0]}" line; then
    echo "fixture: server did not report readiness" >&2
    cat "$work/server.err" >&2
    exit 2
  fi
  BASE=${line##* }
}

start_server
check "server reports a loopback url" test -n "${BASE:-}"

req() { # req <body> [token] [extra curl args...] -> body in $work/out, code in $CODE
  local body=$1 tok=${2-$TOKEN}
  shift $(($# > 1 ? 2 : $#))
  local args=(-sS --max-time 10 -o "$work/out" -w '%{http_code}' -H 'Content-Type: application/json' --data-binary "$body")
  [ -z "$tok" ] || args+=(-H "Authorization: Bearer $tok")
  CODE=$(curl "${args[@]}" "$@" "$BASE/")
}
rpc() { # rpc <method> <text>
  jq -nc --arg m "$1" --arg t "$2" '{jsonrpc:"2.0", id:"1", method:$m, params:{message:{role:"ROLE_USER", messageId:"m1", parts:[{text:$t}]}}}'
}
ack() { jq -r '[.. | objects | .text? // empty] | join(" ")' "$work/out"; }
state() { jq -r '.result.task.status.state // .result.status.state // empty' "$work/out"; }
nwt() { git -C "$src" worktree list | wc -l; }
claims() { grep -c 'OUTCOME=in_progress' "$XS_STUB_LOG" || true; }

envelope() { # envelope <subject> [extra brief text]
  printf 'subject: %s\nrepo: proj\nbase: main\nlane: probe\n\nREQUIREMENTS LOCK\ncount: 1\nnaming: out-1.txt\nstyle: plain\nsubject: x\npublish: no\n\nWrite out-1.txt. %s\n' "$1" "${2:-}"
}

# --- card and health -----------------------------------------------------------
code=$(curl -sS --max-time 5 -o "$work/card" -w '%{http_code}' "$BASE/.well-known/agent-card.json")
check "card is public (200)" test "$code" = 200
check "card advertises exactly one skill, coding-handoff" test "$(jq -c '[.skills[].id]' "$work/card")" = '["coding-handoff"]'
check "card name comes from A2A_AGENT_NAME" test "$(jq -r .name "$work/card")" = fixture-worker
check "card has supportedInterfaces url" jq -e '.supportedInterfaces[0].url | startswith("http")' "$work/card" >/dev/null
code=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "$BASE/.well-known/agent.json")
check "agent.json alias is public (200)" test "$code" = 200
code=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "$BASE/health")
check "health is public (200)" test "$code" = 200

# --- auth, version, methods ----------------------------------------------------
req "$(rpc SendMessage hi)" "$BAD"
check "bad bearer is 401" test "$CODE" = 401
req "$(rpc SendMessage hi)" ""
check "missing bearer is 401" test "$CODE" = 401
req "$(rpc SendMessage hi)" "$TOKEN" -H 'A2A-Version: 0.3'
check "wrong A2A-Version is refused (400)" test "$CODE" = 400
req '{"jsonrpc":"2.0","id":"2","method":"tasks/cancel","params":{}}'
check "unknown method is JSON-RPC -32601" test "$(jq -r .error.code "$work/out")" = -32601
req "$(rpc SendMessage "$(head -c 70000 /dev/zero | tr '\0' a)")"
check "body over 64 KiB is 413" test "$CODE" = 413

# --- refused envelopes ---------------------------------------------------------
before=$(nwt)
req "$(rpc SendMessage "$(envelope proj:nolock | sed '/REQUIREMENTS LOCK/,/publish/d')")"
check "envelope without REQUIREMENTS LOCK is a failed task" test "$(state)" = TASK_STATE_FAILED
check "refusal says why" grep -q 'REQUIREMENTS LOCK' <<<"$(ack)"
req "$(rpc SendMessage "$(envelope proj:badrepo | sed 's/^repo: proj/repo: ..\/etc/')")"
check "unknown repo name is refused" grep -q 'allowlist' <<<"$(ack)"
req "$(rpc SendMessage "$(envelope proj:badbase | sed 's/^base: main/base: ..\/..\/etc/')")"
check "path-traversal base is refused" test "$(state)" = TASK_STATE_FAILED
req "$(rpc SendMessage "$(envelope proj:dashbase | sed 's/^base: main/base: --upload-pack=x/')")"
check "leading-dash base is refused" test "$(state)" = TASK_STATE_FAILED
req "$(rpc SendMessage "$(envelope proj:badlane | sed 's/^lane: probe/lane: ..\/x/')")"
check "path-traversal lane is refused" test "$(state)" = TASK_STATE_FAILED
check "refusals created no worktree" test "$(nwt)" = "$before"
check "refusals posted no xs claim" test "$(claims)" = 0
check "no tmux call for a refusal" test ! -s "$TMUX_STUB_LOG"

# --- accepted envelope and dedupe ---------------------------------------------
SUBJ=proj:task-1
t0=$(date +%s%N)
req "$(rpc SendMessage "$(envelope "$SUBJ")")"
ms=$((($(date +%s%N) - t0) / 1000000))
check "valid envelope is acked (working)" test "$(state)" = TASK_STATE_WORKING
check "ack came back in under 5 s (${ms} ms)" test "$ms" -lt 5000
ack1=$(ack)
check "ack carries subject, xs link, branch and worktree" grep -qE 'subject=proj:task-1 xs=xs:proj:task-1 branch=a2a/probe/[a-z0-9-]+ worktree=probe-' <<<"$ack1"
check "ack has no uid= output" test -z "$(grep -oE 'uid=[0-9]+' <<<"$ack1")"
check "result is the v1.0 task oneof" jq -e '.result.task.id and .result.task.artifacts[0].parts[0].text' "$work/out" >/dev/null
check "a worktree was added" test "$(nwt)" = $((before + 1))
branch=$(grep -oE "branch=[^ ]+" <<<"$ack1" | head -1 | cut -d= -f2)
check "branch a2a/<lane>/<slug> exists in the repo" git -C "$src" rev-parse --verify -q "refs/heads/$branch" >/dev/null
check "exactly one in_progress claim posted" test "$(claims)" = 1
check "claim carries the subject and worker name" grep -q 'SUBJECT=proj:task-1 OUTCOME=in_progress SOURCE=fixture-worker' "$XS_STUB_LOG"
check "tmux session a2a-probe started with the pane marker" grep -q 'new-session -d -s a2a-probe .*env AGENT_SESSION=probe sleep 1' "$TMUX_STUB_LOG"
check "brief was pasted through a named buffer with one Enter" grep -q 'paste-buffer' "$TMUX_STUB_LOG"
check "brief file holds the lock and the report footer" grep -q 'WORKER CONTEXT' "$work"/state/briefs/*.md
tid=$(jq -r .result.task.id "$work/out")

req "$(rpc SendMessage "$(envelope "$SUBJ")")"
check "duplicate subject returns the same ack" test "$(ack | head -1)" = "$(head -1 <<<"$ack1")"
check "duplicate subject returns the same task id" test "$(jq -r .result.task.id "$work/out")" = "$tid"
check "duplicate created no second worktree" test "$(nwt)" = $((before + 1))
check "duplicate posted no second claim" test "$(claims)" = 1
check "duplicate started no second tmux window" test "$(grep -c 'new-session\|new-window' "$TMUX_STUB_LOG")" = 1

req "{\"jsonrpc\":\"2.0\",\"id\":\"3\",\"method\":\"GetTask\",\"params\":{\"id\":\"$tid\"}}"
check "GetTask returns the stored task" test "$(jq -r .result.id "$work/out")" = "$tid"
req '{"jsonrpc":"2.0","id":"4","method":"tasks/get","params":{"id":"task-nope"}}'
check "tasks/get on an unknown id is an error" test "$(jq -r .error.code "$work/out")" = -32001

# --- injection -----------------------------------------------------------------
req "$(rpc SendMessage "$(envelope proj:inject '$(touch /tmp/a2a-worker-pwn-marker) `touch /tmp/a2a-worker-pwn-marker`; touch /tmp/a2a-worker-pwn-marker
$(touch /tmp/a2a-worker-pwn-marker)')")"
check "metacharacter brief is accepted as data" test "$(state)" = TASK_STATE_WORKING
check "no marker file was created by the brief" test ! -e /tmp/a2a-worker-pwn-marker
check "brief text stayed out of tmux argv" test -z "$(grep -F 'touch' "$TMUX_STUB_LOG")"
check "brief text stayed out of xs env stub" test -z "$(grep -F 'touch' "$XS_STUB_LOG")"
req "$(rpc SendMessage "$(envelope 'proj:$(touch /tmp/a2a-worker-pwn-marker)')")"
check "metacharacter subject is refused" test "$(state)" = TASK_STATE_FAILED
check "no marker file from the subject either" test ! -e /tmp/a2a-worker-pwn-marker

# --- restart persistence -------------------------------------------------------
kill "$SRV_PID" 2>/dev/null
wait "$SRV_PID" 2>/dev/null
SRV_PID=""
start_server
n=$(nwt)
c=$(claims)
req "$(rpc SendMessage "$(envelope "$SUBJ")")"
check "after restart the duplicate gets the same ack" test "$(ack | head -1)" = "$(head -1 <<<"$ack1")"
check "after restart no worktree or claim is added" test "$(nwt)" = "$n" -a "$(claims)" = "$c"

# --- the FEAT-002 probe against this worker -----------------------------------
cat >"$work/peers.toml" <<EOF
[[peer]]
name = "fixture-worker"
url = "$BASE"
role = "worker"
token_env = "FIXTURE_A2A_TOKEN"
EOF
A2A_PEERS_FILE="$work/peers.toml" FIXTURE_A2A_TOKEN="$TOKEN" FORMAT=json A2A_PROBE_TIMEOUT=60 \
  bash "$repo/scripts/task/a2a-probe.sh" >"$work/probe.json" 2>"$work/probe.err"
probe_rc=$?
row=$(jq -c '.[] | select(.peer == "fixture-worker")' "$work/probe.json" 2>/dev/null)
check "probe: card PASS" test "$(jq -r .card <<<"$row")" = PASS
check "probe: bad_token PASS" test "$(jq -r .bad_token <<<"$row")" = PASS
check "probe: ping PASS" test "$(jq -r .ping <<<"$row")" = PASS
check "probe: dedupe PASS" test "$(jq -r .dedupe <<<"$row")" = PASS
check "probe: separation PASS" test "$(jq -r .separation <<<"$row")" = PASS
check "probe exits 0 against the worker (rc $probe_rc)" test "$probe_rc" = 0

# --- no tokens in the worker's own output, no shell=True ------------------------
check "no bearer token in the server log" test -z "$(grep -F "$TOKEN" "$work/server.err")"
check "worker has no shell=True and no os.system" test -z "$(grep -nE 'shell[[:space:]]*=[[:space:]]*True|os\.system|os\.popen' "$dir/a2a_worker.py")"

# --- helper scripts ------------------------------------------------------------
: >"$XS_STUB_LOG"
A2A_WORKER_XS_CMD="$work/bin/xs-stub" BRANCH=a2a/probe/x COMMITS=abc1234 GATE=pass bash "$dir/report.sh" proj:task-1 done
check "report.sh posts a done turn" grep -q 'SUBJECT=proj:task-1 OUTCOME=done' "$XS_STUB_LOG"
A2A_WORKER_XS_CMD="$work/bin/xs-stub" COMMITS='abc1234 x' bash "$dir/report.sh" proj:task-1 done 2>/dev/null
check "report.sh rejects a bad COMMITS" test "$?" = 2
bash "$dir/launch.sh" 'bad lane' w /tmp /tmp/x 2>/dev/null
check "launch.sh rejects a bad lane" test "$?" = 2
A2A_INSTALL_PREFIX="$work/opt" A2A_INSTALL_UNIT_DIR="$work/unit" A2A_INSTALL_ETC="$work/etc" \
  bash "$dir/install.sh" --files-only >/dev/null
check "install.sh --files-only lays out the worker and unit" test -f "$work/opt/a2a_worker.py" -a -f "$work/unit/a2a-worker.service" -a -f "$work/etc/env.example"
check "installed env template holds no values" test -z "$(grep -vE '^(#|$)|^[A-Z0-9_]+=$' "$work/etc/env.example")"
check "unit pins the tailnet address" grep -q '^Environment=A2A_HOST=100.103.100.122$' "$work/unit/a2a-worker.service"
check "unit is hardened" grep -q '^NoNewPrivileges=true$' "$work/unit/a2a-worker.service"

# --- start without tokens ------------------------------------------------------
env -i PATH="$PATH" HOME="$work" A2A_PORT=0 A2A_WORKER_STATE="$work/s2" timeout 10 python3 "$dir/a2a_worker.py" >/dev/null 2>&1
rc=$?
check "worker refuses to start without a token (rc $rc)" test "$rc" != 0 -a "$rc" != 124

[ "$fail" = 0 ] && echo "a2a-worker fixture: all cases pass"
exit "$fail"
