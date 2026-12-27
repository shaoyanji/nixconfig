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
# the brief never run; the real probe, run with --handoff and a valid envelope,
# passes handoff, dedupe and envelope_guard against it; the brief reaches the pane
# as a one-line bracketed paste naming the 0600 brief file; control characters are
# stripped from the brief; a failed launch removes its worktree and branch and the
# same subject can be retried; a duplicate that arrives during a launch gets the
# submitted ack; two tasks in one lane launch one after the other; a record left
# launching by a crash is failed on restart and can be retried; an
# A2A_WORKER_LANES list with no valid entry refuses to start; a git call in the
# failed-launch cleanup that times out still ends in a failed record and an xs
# failure claim; a failed brief delivery is logged to deliver.log.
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
[ "${1:-}" = paste-buffer ] && [ -e "$(dirname "$0")/../tmux.fail" ] && { echo "no such pane" >&2; exit 1; }
exit 0
STUB
cat >"$work/bin/xs-stub" <<'STUB'
#!/usr/bin/env bash
echo "SUBJECT=$SUBJECT OUTCOME=$OUTCOME SOURCE=$SOURCE BRANCH=${BRANCH:-}" >>"$(dirname "$0")/../xs.log"
f="$(dirname "$0")/../xs-notify.fifo"
[ "$SUBJECT" = proj:conc-2 ] && [ -p "$f" ] && echo claimed >"$f"
exit 0
STUB
realgit=$(command -v git)
cat >"$work/bin/git" <<STUB
#!/usr/bin/env bash
w=\$(dirname "\$0")/..
case "\$*" in
  *"worktree remove"*) [ -e "\$w/git.hang" ] && read -r -t 20 _ <"\$w/git.fifo" ;;
esac
exec "$realgit" "\$@"
STUB
chmod +x "$work/bin/tmux" "$work/bin/xs-stub" "$work/bin/git"
mkfifo "$work/git.fifo"

# A real repo with one commit on branch main.
src="$work/src"
git init -q -b main "$src"
git -C "$src" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init

TOKEN="fixture-token-$$"
BAD="not-$TOKEN"

start_server() {
  coproc SRV {
    env -i PATH="$work/bin:$PATH" HOME="$work" A2A_PORT=0 A2A_AGENT_NAME=fixture-worker ${SRV_LAUNCH:+A2A_WORKER_LAUNCH="$SRV_LAUNCH"} \
      A2A_WORKER_TOKENS="probe:$TOKEN" A2A_WORKER_REPOS="proj=$src" A2A_WORKER_STATE="${SRV_STATE:-$work/state}" \
      A2A_WORKER_XS_CMD="$work/bin/xs-stub" AGENT_TURNS_TOKEN=xs-placeholder A2A_WORKER_DELIVER_DETACH=0 \
      A2A_WORKER_BOOT_WAIT=0 A2A_WORKER_AGENT_CMD="sleep 1" A2A_WORKER_CLEANUP_TIMEOUT=1 \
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
check "agent is told to read the brief file in one line" grep -qE 'set-buffer -b a2a-[0-9]+ -- Read the task brief in .*/briefs/proj-task-1-[0-9a-f]+\.md ' "$TMUX_STUB_LOG"
check "the line is a bracketed paste (paste-buffer -p) followed by Enter" grep -q 'paste-buffer -p -b a2a-' "$TMUX_STUB_LOG"
check "the brief text itself never reached tmux" test -z "$(grep -F 'Write out-1.txt' "$TMUX_STUB_LOG")"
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
probe_repo = "proj"
probe_base = "main"
EOF
n_before=$(nwt)
c_before=$(claims)
A2A_PEERS_FILE="$work/peers.toml" FIXTURE_A2A_TOKEN="$TOKEN" FORMAT=json A2A_PROBE_TIMEOUT=60 HANDOFF=1 \
  bash "$repo/scripts/task/a2a-probe.sh" >"$work/probe.json" 2>"$work/probe.err"
probe_rc=$?
row=$(jq -c '.[] | select(.peer == "fixture-worker")' "$work/probe.json" 2>/dev/null)
check "probe: card PASS" test "$(jq -r .card <<<"$row")" = PASS
check "probe: bad_token PASS" test "$(jq -r .bad_token <<<"$row")" = PASS
check "probe: ping PASS" test "$(jq -r .ping <<<"$row")" = PASS
check "probe: offline_fast PASS" test "$(jq -r .offline_fast <<<"$row")" = PASS
check "probe: handoff PASS (valid envelope, state working, xs link)" test "$(jq -r .handoff <<<"$row")" = PASS
check "probe: dedupe PASS (repeat returns the stored task)" test "$(jq -r .dedupe <<<"$row")" = PASS
check "probe: envelope_guard PASS (no envelope is refused)" test "$(jq -r .envelope_guard <<<"$row")" = PASS
check "probe: score is 7/7" test "$(jq -r .score <<<"$row")" = 7/7
check "probe handoff really cut one worktree and posted one claim" test "$(nwt)" = $((n_before + 1)) -a "$(claims)" = $((c_before + 1))
check "probe exits 0 against the worker (rc $probe_rc)" test "$probe_rc" = 0

# --- launch failure, concurrency, control characters, lanes ---------------------
kill "$SRV_PID" 2>/dev/null
wait "$SRV_PID" 2>/dev/null
SRV_PID=""
mkdir -p "$work/state2"
cat >"$work/launchstub.sh" <<'STUB'
#!/usr/bin/env bash
w=$(dirname "$0")
echo "begin $2" >>"$w/launch.log"
case "$2" in *conc-2*) [ -p "$w/b-begin.fifo" ] && echo begun >"$w/b-begin.fifo" ;; esac
case "$(cat "$w/launch.mode" 2>/dev/null)" in
  fail) echo "tmux exploded" >&2; echo "end $2" >>"$w/launch.log"; exit 1 ;;
  hold)
    if [ -e "$w/hold.once" ]; then
      rm -f "$w/hold.once"
      echo started >"$w/started.fifo"
      read -r -t 20 _ <"$w/release.fifo"
    fi ;;
esac
echo "end $2" >>"$w/launch.log"
exit 0
STUB
chmod +x "$work/launchstub.sh"
mkfifo "$work/started.fifo" "$work/release.fifo" "$work/xs-notify.fifo" "$work/b-begin.fifo"
SRV_STATE="$work/state2" SRV_LAUNCH="$work/launchstub.sh"
start_server
nbranch() { git -C "$src" branch --list "a2a/probe/$1-*" | wc -l; }

n=$(nwt)
echo fail >"$work/launch.mode"
req "$(rpc SendMessage "$(envelope proj:retry-1)")"
check "launch failure returns a failed task with the reason" test "$(state)" = TASK_STATE_FAILED -a -n "$(grep -o 'launch failed: tmux exploded' <<<"$(ack)")"
check "launch failure removed its worktree" test "$(nwt)" = "$n"
check "launch failure removed its branch" test "$(nbranch proj-retry-1)" = 0
req '{"jsonrpc":"2.0","id":"5","method":"GetTask","params":{"id":"proj:retry-1"}}'
check "GetTask reports the failed task" test "$(jq -r .result.status.state "$work/out")" = TASK_STATE_FAILED
echo ok >"$work/launch.mode"
req "$(rpc SendMessage "$(envelope proj:retry-1)")"
check "the same subject can be retried after a launch failure" test "$(state)" = TASK_STATE_WORKING
check "the retry cut the worktree and branch" test "$(nwt)" = $((n + 1)) -a "$(nbranch proj-retry-1)" = 1
req "$(rpc SendMessage "$(envelope proj:retry-1)")"
check "after the retry succeeded a repeat is a duplicate" test "$(nwt)" = $((n + 1)) -a "$(state)" = TASK_STATE_WORKING

echo fail >"$work/launch.mode"
: >"$work/git.hang"
req "$(rpc SendMessage "$(envelope proj:hang-1)")"
rm -f "$work/git.hang"
check "a cleanup git call that times out still returns a failed task" test "$(state)" = TASK_STATE_FAILED -a -n "$(grep -o 'launch failed: tmux exploded' <<<"$(ack)")"
req '{"jsonrpc":"2.0","id":"7","method":"GetTask","params":{"id":"proj:hang-1"}}'
check "the record reached failed despite the cleanup timeout" test "$(jq -r .result.status.state "$work/out")" = TASK_STATE_FAILED
check "the xs failure claim was still posted" grep -q 'SUBJECT=proj:hang-1 OUTCOME=failed' "$XS_STUB_LOG"
check "the cleanup timeout was logged" grep -q 'cleanup: git worktree failed' "$work/server.err"

echo hold >"$work/launch.mode"
: >"$work/hold.once"
n=$(nwt)
curl -sS --max-time 20 -o "$work/out-a" -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
  --data-binary "$(rpc SendMessage "$(envelope proj:conc-1)")" "$BASE/" &
pa=$!
if read -r -t 10 line <"$work/started.fifo"; then ok "first launch is held inside the launcher"; else bad "first launch never started"; fi
req "$(rpc SendMessage "$(envelope proj:conc-1)")"
check "duplicate during a launch is answered as submitted, not working" test "$(state)" = TASK_STATE_SUBMITTED -a -n "$(grep -o 'state=launching' <<<"$(ack)")"
check "the concurrent duplicate cut no second worktree" test "$(nwt)" = $((n + 1))
curl -sS --max-time 20 -o "$work/out-b" -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
  --data-binary "$(rpc SendMessage "$(envelope proj:conc-2)")" "$BASE/" &
pb=$!
if read -r -t 10 line <"$work/xs-notify.fifo"; then ok "second task reached its claim while the lane launch is held"; else bad "second task never reached its claim"; fi
exec 7<>"$work/b-begin.fifo"
if read -r -t 1 -u 7 line; then bad "second launch began while the lane launch was held"; else ok "second launch did not begin while the lane launch was held"; fi
timeout 10 bash -c 'echo go >"$1"' _ "$work/release.fifo"
if read -r -t 10 -u 7 line; then ok "second launch began after the first was released"; else bad "second launch never began"; fi
exec 7>&-
wait "$pa" "$pb"
check "first task is working after the launch finished" test "$(jq -r .result.task.status.state "$work/out-a")" = TASK_STATE_WORKING
check "second task in the same lane is working" test "$(jq -r .result.task.status.state "$work/out-b")" = TASK_STATE_WORKING
mapfile -t ev < <(tail -n 4 "$work/launch.log")
check "same-lane launches ran one after the other (begin end begin end)" test "${ev[0]%% *}" = begin -a "${ev[1]%% *}" = end -a "${ev[0]#* }" = "${ev[1]#* }" -a "${ev[2]%% *}" = begin -a "${ev[3]%% *}" = end -a "${ev[2]#* }" = "${ev[3]#* }"
req "$(rpc SendMessage "$(envelope proj:conc-1)")"
check "after the launch the duplicate is working again" test "$(state)" = TASK_STATE_WORKING

echo ok >"$work/launch.mode"
ctl=$(printf 'before\033]0;pwn\007 ESC\033[2J \003 CTRL-C\r\nCRLFLINE\t tab\xc2\x9b31m C1 AFTERCTL')
req "$(rpc SendMessage "$(envelope proj:ctl-1 "$ctl")")"
check "a brief with control characters is accepted" test "$(state)" = TASK_STATE_WORKING
bf=$(ls "$work"/state2/briefs/proj-ctl-1-*.md)
check "the brief file has no ESC, BEL, CR, C0 or C1 control characters" python3 -c '
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
sys.exit(1 if re.search(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]", t) else 0)' "$bf"
check "the text around the control characters is kept" test -n "$(grep -E 'pwn.*CTRL-C' "$bf")" -a -n "$(grep CRLFLINE "$bf")" -a -n "$(grep AFTERCTL "$bf")"
check "the brief file is mode 0600" test "$(stat -c %a "$bf")" = 600

kill "$SRV_PID" 2>/dev/null
wait "$SRV_PID" 2>/dev/null
SRV_PID=""
python3 - "$work/state2/subjects.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["proj:crash-1"] = {"taskId": "task-crash", "contextId": "ctx-crash", "state": "TASK_STATE_SUBMITTED", "lane": "probe",
                     "repo": "proj", "branch": "a2a/probe/x", "worktree": "probe-x", "ack": "subject=proj:crash-1 state=launching"}
json.dump(d, open(p, "w"))
PY
start_server
req '{"jsonrpc":"2.0","id":"6","method":"GetTask","params":{"id":"proj:crash-1"}}'
check "a record left launching by a crash is failed on restart" test "$(jq -r .result.status.state "$work/out")" = TASK_STATE_FAILED
req "$(rpc SendMessage "$(envelope proj:crash-1)")"
check "that subject can then be retried" test "$(state)" = TASK_STATE_WORKING
kill "$SRV_PID" 2>/dev/null
wait "$SRV_PID" 2>/dev/null
SRV_PID=""

env -i PATH="$PATH" HOME="$work" A2A_PORT=0 A2A_WORKER_TOKENS="probe:$TOKEN" A2A_WORKER_LANES='Bad Lane,../x,UPPER' \
  A2A_WORKER_STATE="$work/s3" timeout 10 python3 "$dir/a2a_worker.py" >"$work/lanes.out" 2>"$work/lanes.err"
rc=$?
check "a lane list with no valid entry refuses to start (rc $rc)" test "$rc" != 0 -a "$rc" != 124
check "the refusal names A2A_WORKER_LANES" grep -q 'A2A_WORKER_LANES' "$work/lanes.err"
check "no listening line was printed" test ! -s "$work/lanes.out"

# --- delivery failures are logged, not dropped -----------------------------------
mkdir -p "$work/dstate/briefs" "$work/dwt"
: >"$work/dstate/briefs/b.md"
: >"$work/tmux.fail"
env -i PATH="$work/bin:$PATH" HOME="$work" A2A_WORKER_DELIVER_DETACH=0 A2A_WORKER_BOOT_WAIT=0 A2A_WORKER_AGENT_CMD="sleep 1" \
  timeout 120 bash "$dir/launch.sh" probe dwin "$work/dwt" "$work/dstate/briefs/b.md" >/dev/null 2>&1
rm -f "$work/tmux.fail"
check "a failed paste is written to deliver.log in the state dir" grep -q 'deliver a2a-probe:dwin: paste-buffer failed' "$work/dstate/deliver.log"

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
