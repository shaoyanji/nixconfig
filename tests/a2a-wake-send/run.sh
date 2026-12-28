#!/usr/bin/env bash
# Fixture for scripts/task/a2a-wake-send.sh with stub instabox and stub curl.
# Pins: wake runs before any curl, the card check is bounded (--max-time, --retry 5),
# the token never reaches argv, a dead card gives exit 4, a refused task (error key, TASK_STATE_FAILED or a non-JSON body) exit 5,
# a failed wake exit 3 with no curl call, bad usage exit 2.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../../scripts/task/a2a-wake-send.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
export LOG="$work/log"
export DEFAULT_REPLY='{"result":{"task":{"status":{"state":"working"}}}}'
cat >"$work/wake.sh" <<'S'
#!/usr/bin/env bash
echo "wake $*" >>"$LOG"
[ "${STUB_WAKE_FAIL:-0}" = 1 ] && exit 1
exit 0
S
cat >"$work/bin/curl" <<'S'
#!/usr/bin/env bash
echo "curl $*" >>"$LOG"
case "$*" in
  *agent-card.json*) [ "${STUB_CARD_DEAD:-0}" = 1 ] && exit 7; exit 0 ;;
esac
printf '%s' "${STUB_REPLY:-$DEFAULT_REPLY}"
S
chmod +x "$work/bin/curl"
printf 'subject: nixconfig:t1\nrepo: nixconfig\n' >"$work/env.txt"
export PATH="$work/bin:$PATH" INSTABOX_SH="$work/wake.sh" A2A_SEND_TOKEN=S3CRET
run() { : >"$LOG"; timeout 60 bash "$script" "$@" >"$work/out" 2>"$work/err"; echo $?; }

rc=$(run clanker http://100.0.0.1:9900 "$work/env.txt")
[ "$rc" = 0 ] && ok "send ok" || bad "send rc=$rc"
[ "$(head -1 "$LOG")" = "wake wake clanker" ] && ok "wake first" || bad "wake not first: $(head -1 "$LOG")"
grep -q -- '--max-time 5 --retry 5' "$LOG" && ok "card bounded" || bad "card not bounded"
grep -q S3CRET "$LOG" && bad "token in argv" || ok "token not in argv"
grep -q S3CRET "$work/out" "$work/err" && bad "token printed" || ok "token not printed"

rc=$(STUB_CARD_DEAD=1 run clanker http://x:1 "$work/env.txt")
[ "$rc" = 4 ] && ok "dead card 4" || bad "dead card rc=$rc"
grep -q 'POST\|data-binary' "$LOG" && bad "posted after dead card" || ok "no post after dead card"

rc=$(STUB_REPLY='{"error":{"code":-32050}}' run clanker http://x:1 "$work/env.txt")
[ "$rc" = 5 ] && ok "refused 5" || bad "refused rc=$rc"

refused='{"jsonrpc":"2.0","id":"1","result":{"task":{"id":"t","status":{"state":"TASK_STATE_FAILED","message":{"parts":[{"text":"state=refused reason=repo is not in the allowlist"}]}}}}}'
rc=$(STUB_REPLY="$refused" run clanker http://x:1 "$work/env.txt")
[ "$rc" = 5 ] && ok "worker refusal (TASK_STATE_FAILED, no error key) 5" || bad "worker refusal rc=$rc"
grep -q 'did not accept' "$work/err" && ok "refusal says so on stderr" || bad "no refusal message"

rc=$(STUB_REPLY='<html>captive portal</html>' run clanker http://x:1 "$work/env.txt")
[ "$rc" = 5 ] && ok "non-JSON 200 is 5" || bad "non-JSON reply rc=$rc"

rc=$(STUB_REPLY='{"jsonrpc":"2.0","id":"1","result":{"task":{"id":"t","status":{"state":"TASK_STATE_WORKING"}}}}' run clanker http://x:1 "$work/env.txt")
[ "$rc" = 0 ] && ok "TASK_STATE_WORKING reply 0" || bad "working reply rc=$rc"

rc=$(STUB_WAKE_FAIL=1 run clanker http://x:1 "$work/env.txt")
[ "$rc" = 3 ] && ok "wake fail 3" || bad "wake fail rc=$rc"
grep -q '^curl' "$LOG" && bad "curl after failed wake" || ok "no curl after failed wake"

rc=$(run 'Bad Name' http://x:1 "$work/env.txt"); [ "$rc" = 2 ] && ok "bad name 2" || bad "bad name rc=$rc"
rc=$(run clanker ftp://x "$work/env.txt"); [ "$rc" = 2 ] && ok "bad url 2" || bad "bad url rc=$rc"
rc=$(run clanker http://x:1); [ "$rc" = 2 ] && ok "usage 2" || bad "usage rc=$rc"
[ "$fail" = 0 ] && echo "all cases pass"
exit "$fail"
