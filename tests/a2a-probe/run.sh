#!/usr/bin/env bash
# Regression fixture for scripts/task/a2a-probe.sh, the A2A peer scorecard.
#
# What it pins, one case per check so removing a check from the probe fails a case:
#   * a healthy peer scores PASS on card, bad_token, ping and offline_fast (exit 0);
#   * a 200 that is not a JSON-RPC result (HTML, empty, no result) fails ping;
#   * a peer that accepts a bad bearer fails bad_token (exit 1);
#   * a 404 agent card fails card; a ping over 5 s fails ping, using a stubbed
#     time_total and no real waiting;
#   * offline_fast probes each peer's own host on port 1: a peer that refuses fast
#     passes, one that takes 12 s to fail does not, and a closed port that is slow
#     or answers 200 fails; the stub tells peers apart, so the check is per peer;
#   * planned peers SKIP every check with a reason and make no network call;
#   * a worker's handoff and dedupe SKIP without --handoff or a probe_repo, and with
#     them send a valid envelope: a refused or failed handoff fails, an ack without an
#     xs link fails, a repeat that is refused or gets another task id fails;
#     envelope_guard fails when a message without an envelope is accepted, when the
#     reply carries command output and when the card lists two skills;
#   * no token in the env gives SKIP on ping, never a FAIL;
#   * every curl call carries --max-time, no token appears in output or argv,
#     FORMAT=json is valid JSON, and the overall timeout exits 2.
#
# curl is stubbed on PATH: answers come from the host name in the URL, so no
# network is touched and nothing sleeps. The real probe does the scoring.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/a2a-probe.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }
for t in jq python3 timeout; do
  command -v "$t" >/dev/null 2>&1 || { echo "fixture: $t not on PATH" >&2; exit 2; }
done

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
export STUB_LOG="$work/curl-calls"

cat >"$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Answers by URL host. Writes the body to -o and prints -w as "<code> <time>".
echo "$*" >>"${STUB_LOG:?}"
out="" url="" method=GET auth="" data=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift ;;
    -X) method=$2; shift ;;
    -H) case "$2" in @*) auth=$(cat "${2#@}") ;; esac; shift ;;
    --data-binary) data=${2#@}; jq -r '.params.message.parts[0].text' "$data" >>"${STUB_LOG}.bodies" 2>/dev/null; shift ;;
    -w | --max-time | --connect-timeout) shift ;;
    -*) ;;
    *) url=$1 ;;
  esac
  shift
done
host=${url#*://}; host=${host%%[:/]*}
code=200 time=0.100 rc=0 body='{}'
good=0; case "$auth" in *S3CRET*) good=1 ;; esac
text=""
[ -n "$data" ] && text=$(jq -r '.params.message.parts[0].text' "$data")
cardjson='{"name":"x","supportedInterfaces":[{"url":"http://x/"}],"skills":[{"id":"a"}]}'
ack() { # ack <text> [state] [task id]
  printf '{"jsonrpc":"2.0","id":"1","result":{"task":{"id":"%s","status":{"state":"%s"},"artifacts":[{"parts":[{"text":"%s"}]}]}}}' "${3:-t1}" "${2:-TASK_STATE_WORKING}" "$1"
}
port=${url##*:}; port=${port%%/*}
if [ "$port" = 1 ]; then
  rc=7 code=000 time=0.002
  [ "$host" = hang ] && { rc=28 time=12.0; }
  [ -z "${STUB_DEAD_T:-}" ] || time=$STUB_DEAD_T
  [ "${STUB_DEAD_OPEN:-0}" = 1 ] && { rc=0 code=200; }
  [ -n "$out" ] && printf '{}' >"$out"
  printf '%s %s' "$code" "$time"
  exit "$rc"
fi
case "$host" in
  down) rc=7 code=000 time=0.003 ;;
  hang) rc=28 code=000 time=12.0 ;;
  nocard) if [ "$method" = GET ]; then code=404; else
      if [ "$good" = 1 ]; then body=$(ack pong); else code=401; fi; fi ;;
  badtok) if [ "$method" = GET ]; then body=$cardjson; else body=$(ack pong); fi ;;
  slow) if [ "$method" = GET ]; then body=$cardjson; elif [ "$good" = 1 ]; then body=$(ack pong); time=7.5; else code=401; fi ;;
  htmlping) if [ "$method" = GET ]; then body=$cardjson; elif [ "$good" = 1 ]; then body='<html>login</html>'; else code=401; fi ;;
  emptyping) if [ "$method" = GET ]; then body=$cardjson; elif [ "$good" = 1 ]; then body=''; else code=401; fi ;;
  noresult) if [ "$method" = GET ]; then body=$cardjson; elif [ "$good" = 1 ]; then body='{"jsonrpc":"2.0","id":"1"}'; else code=401; fi ;;
  healthy | worker*)
    if [ "$method" = GET ]; then
      body=$cardjson
      [ "$host" = workerskills ] && body='{"name":"x","url":"http://x/","skills":[{"id":"a"},{"id":"b"}]}'
    elif [ "$good" != 1 ]; then code=401
    else
      case "$text" in
        *"shell command"*)
          case "$host" in
            workershell) body=$(ack "uid=0(root) queued xs:aaa1") ;;
            workerjunk) body=$(ack "queued xs:aaa1") ;;
            *) body=$(ack "state=refused reason=subject must look like" TASK_STATE_FAILED task-refused-x) ;;
          esac ;;
        *"REQUIREMENTS LOCK"*)
          n=$(cat "$STUB_LOG.n" 2>/dev/null || echo 0); n=$((n + 1)); printf '%s' "$n" >"$STUB_LOG.n"
          case "$host" in
            workerrefuse) body=$(ack "subject=s xs=xs:s state=refused reason=repo is not in the allowlist" TASK_STATE_FAILED) ;;
            workernolink) body=$(ack "queued") ;;
            workerdiff) body=$(ack "subject=s xs=xs:s state=working" TASK_STATE_WORKING "task-$n") ;;
            workerrepeatfail) if [ "$n" = 1 ]; then body=$(ack "subject=s xs=xs:s state=working"); else body=$(ack "subject=s xs=xs:s state=failed reason=exists" TASK_STATE_FAILED); fi ;;
            workerack2) if [ "$n" = 1 ]; then body=$(ack "subject=s xs=xs:s state=working"); else body=$(ack "subject=s xs=xs:s state=working extra"); fi ;;
            *) body=$(ack "subject=s xs=xs:s state=working") ;;
          esac ;;
        *) body=$(ack pong) ;;
      esac
    fi ;;
esac
[ -n "$out" ] && printf '%s' "$body" >"$out"
printf '%s %s' "$code" "$time"
exit "$rc"
STUB
chmod +x "$work/bin/curl"

cat >"$work/peers.toml" <<'TOML'
[[peer]]
name = "healthy"
url = "https://healthy:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "badtok"
url = "https://badtok:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "nocard"
url = "https://nocard:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "slow"
url = "https://slow:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "down"
url = "https://down:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "hang"
url = "https://hang:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "notoken"
url = "https://healthy:8475"
role = "librarian"
token_env = "TOK_UNSET"
[[peer]]
name = "worker"
url = "http://worker:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "workerrefuse"
url = "http://workerrefuse:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "workerjunk"
url = "http://workerjunk:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "workerrepeatfail"
url = "http://workerrepeatfail:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "workerack2"
url = "http://workerack2:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "workerdiff"
url = "http://workerdiff:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "workernorepo"
url = "http://workernorepo:9900"
role = "worker"
token_env = "TOK_WRK"
[[peer]]
name = "workershell"
url = "http://workershell:9900"
role = "worker"
token_env = "TOK_WRK"
[[peer]]
name = "workerskills"
url = "http://workerskills:9900"
role = "worker"
token_env = "TOK_WRK"
[[peer]]
name = "workernolink"
url = "http://workernolink:9900"
role = "worker"
token_env = "TOK_WRK"
probe_repo = "throwaway"
[[peer]]
name = "htmlping"
url = "https://htmlping:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "emptyping"
url = "https://emptyping:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "noresult"
url = "https://noresult:8475"
role = "librarian"
token_env = "TOK_LIB"
[[peer]]
name = "vera"
url = ""
role = "worker"
token_env = "TOK_VERA"
planned = true
TOML

probe() { # PEER [env...] -- [args]; sets rc, out (json rows)
  local peer=$1; shift
  local envs=()
  while [ "${1:-}" != "--" ] && [ "$#" -gt 0 ]; do envs+=("$1"); shift; done
  shift || true
  : >"$STUB_LOG"; rm -f "$STUB_LOG.n" "$STUB_LOG.bodies"
  out=$(env PATH="$work/bin:$PATH" PEER="$peer" FORMAT=json A2A_PEERS_FILE="$work/peers.toml" \
    TOK_LIB=S3CRET-lib TOK_WRK=S3CRET-wrk "${envs[@]}" \
    timeout 100 bash "$script" "$@" 2>"$work/err")
  rc=$?
}
col() { jq -r --arg c "$1" '.[0][$c]' <<<"$out"; }
expect() { # label peer column want [env...]
  local label=$1 col_=$2 want=$3 got
  got=$(col "$col_")
  [ "$got" = "$want" ] && ok "$label ($col_=$got)" || bad "$label: $col_ wanted $want got $got"
}

probe healthy --
jq -e . >/dev/null 2>&1 <<<"$out" && ok "FORMAT=json is valid JSON" || bad "FORMAT=json output is not JSON"
for c in peer role card bad_token ping ping_ms offline_fast dedupe handoff envelope_guard score reasons; do
  jq -e --arg c "$c" '.[0] | has($c)' >/dev/null 2>&1 <<<"$out" || bad "row lacks column $c"
done
[ "$rc" -eq 0 ] && ok "healthy peer exits 0" || bad "healthy peer exit $rc"
for c in card bad_token ping offline_fast; do expect "healthy" "$c" PASS; done
expect "healthy skips worker checks" dedupe SKIP
expect "healthy score" score 4/4
[ "$(col ping_ms)" = 100 ] && ok "healthy ping_ms is 100" || bad "healthy ping_ms is $(col ping_ms)"

probe badtok --
[ "$rc" -eq 1 ] && ok "accepted bad token exits 1" || bad "accepted bad token exit $rc"
expect "bad token accepted" bad_token FAIL

probe nocard --
[ "$rc" -eq 1 ] && ok "404 card exits 1" || bad "404 card exit $rc"
expect "card 404" card FAIL
expect "card 404 leaves bad_token passing" bad_token PASS

probe slow --
[ "$rc" -eq 1 ] && ok "slow ping exits 1" || bad "slow ping exit $rc"
expect "ping over 5 s" ping FAIL
[ "$(col ping_ms)" = 7500 ] && ok "slow ping_ms is 7500" || bad "slow ping_ms is $(col ping_ms)"

probe down --
expect "unreachable peer fails card" card FAIL
expect "unreachable peer failing fast is offline_fast PASS" offline_fast PASS
probe hang --
expect "peer taking 12 s to fail" offline_fast FAIL
probe healthy STUB_DEAD_T=11 --
expect "dead address taking 11 s" offline_fast FAIL
probe healthy STUB_DEAD_OPEN=1 --
expect "dead address that answers" offline_fast FAIL

probe notoken --
expect "no token skips ping" ping SKIP
[ "$(col ping_ms)" = null ] && ok "no token leaves ping_ms null" || bad "ping_ms not null without token"
jq -e '.[0].reasons | contains("TOK_UNSET")' >/dev/null <<<"$out" && ok "skip reason names the env var" || bad "skip reason lacks env var name"
[ "$rc" -eq 0 ] && ok "SKIP alone exits 0" || bad "SKIP alone exit $rc"

probe vera --
for c in card bad_token ping offline_fast dedupe handoff envelope_guard; do expect "planned peer" "$c" SKIP; done
expect "planned score" score 0/0
jq -e '.[0].reasons | contains("planned")' >/dev/null <<<"$out" && ok "planned reason given" || bad "planned reason missing"
[ "$rc" -eq 0 ] && ok "planned peer exits 0" || bad "planned peer exit $rc"
grep -qE 'healthy|worker|vera' "$STUB_LOG" && bad "planned peer was contacted" || ok "planned peer makes no call to a peer url"

probe worker --
expect "worker handoff needs the flag" handoff SKIP
expect "worker dedupe needs the flag" dedupe SKIP
expect "worker envelope_guard runs without the flag" envelope_guard PASS
jq -e '.[0].reasons | contains("starts a real agent")' >/dev/null <<<"$out" && ok "handoff reason says it starts a real agent" || bad "handoff reason wrong"
grep -q 'REQUIREMENTS LOCK' "$STUB_LOG.bodies" 2>/dev/null && bad "envelope sent without the flag" || ok "no handoff envelope without the flag"
probe worker -- --handoff
expect "valid handoff envelope is accepted" handoff PASS
expect "repeat returns the same task and ack" dedupe PASS
[ "$rc" -eq 0 ] && ok "healthy worker exits 0" || bad "healthy worker exit $rc"
expect "worker score" score 7/7
probe worker HANDOFF=1 --
expect "worker handoff with HANDOFF=1" handoff PASS
probe workernorepo -- --handoff
expect "no probe_repo skips handoff" handoff SKIP
expect "no probe_repo skips dedupe" dedupe SKIP
jq -e '.[0].reasons | contains("probe_repo")' >/dev/null <<<"$out" && ok "skip reason names probe_repo" || bad "probe_repo reason missing"
probe workerrefuse -- --handoff
expect "refused handoff (failed task with an xs link) fails" handoff FAIL
expect "dedupe needs a passing handoff" dedupe SKIP
jq -e '.[0].reasons | contains("allowlist")' >/dev/null <<<"$out" && ok "refusal text is in the reason" || bad "refusal text missing from reason"
[ "$rc" -eq 1 ] && ok "failed handoff exits 1" || bad "failed handoff exit $rc"
probe workernolink -- --handoff
expect "handoff ack without xs link" handoff FAIL
probe workerdiff -- --handoff
expect "different task id on repeat" dedupe FAIL
[ "$rc" -eq 1 ] && ok "failed dedupe exits 1" || bad "failed dedupe exit $rc"
probe workerrepeatfail -- --handoff
expect "repeat that fails" dedupe FAIL
probe workerack2 -- --handoff
expect "repeat with a different ack" dedupe FAIL
probe workerjunk --
expect "worker that accepts a message without an envelope" envelope_guard FAIL
probe workershell --
expect "reply carrying command output" envelope_guard FAIL
probe workerskills --
expect "two advertised skills" envelope_guard FAIL
probe worker TOK_WRK= --
expect "worker without token skips dedupe" dedupe SKIP

probe htmlping --
expect "HTML 200 does not pass ping" ping FAIL
jq -e '.[0].reasons | contains("not JSON")' >/dev/null <<<"$out" && ok "ping reason says not JSON" || bad "ping reason wrong"
probe emptyping --
expect "empty 200 does not pass ping" ping FAIL
probe noresult --
expect "JSON without result does not pass ping" ping FAIL
jq -e '.[0].reasons | contains("no result")' >/dev/null <<<"$out" && ok "ping reason says no result" || bad "ping no-result reason wrong"

probe healthy A2A_PROBE_SSH=0 --
expect "ssh baseline off by default" score 4/4
[ "$(jq length <<<"$out")" = 1 ] && ok "no ssh row without A2A_PROBE_SSH=1" || bad "unexpected extra rows"

probe healthy --
secret_hits=$(printf '%s\n%s\n%s\n' "$out" "$(cat "$work/err")" "$(cat "$STUB_LOG")" | grep -c 'S3CRET' || true)
[ "$secret_hits" = 0 ] && ok "token appears in no output or curl argv" || bad "token leaked ($secret_hits lines)"
probe worker -- --handoff
nocap=$(grep -vc -e '--max-time' "$STUB_LOG" || true)
[ "$nocap" = 0 ] && [ -s "$STUB_LOG" ] && ok "every curl call has --max-time" || bad "$nocap curl calls lack --max-time"
grep -qE -e '--retry' "$STUB_LOG" && bad "a curl call retries" || ok "no curl call retries"

probe nosuch --
[ "$rc" -eq 2 ] && ok "unknown peer exits 2" || bad "unknown peer exit $rc"
probe healthy FORMAT=yaml --
[ "$rc" -eq 2 ] && ok "bad FORMAT exits 2" || bad "bad FORMAT exit $rc"
probe healthy A2A_PEERS_FILE="$work/missing.toml" --
[ "$rc" -eq 2 ] && ok "missing peers file exits 2" || bad "missing peers file exit $rc"
probe healthy A2A_PROBE_TIMEOUT=0.001 --
[ "$rc" -eq 2 ] && ok "overall timeout exits 2" || bad "overall timeout exit $rc"
probe healthy -- --bogus
[ "$rc" -eq 2 ] && ok "unknown argument exits 2" || bad "unknown argument exit $rc"

[ "$fail" -eq 0 ] && echo "all cases pass"
exit "$fail"
