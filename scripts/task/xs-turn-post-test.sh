#!/usr/bin/env bash
# checks:agents:xs-post — offline cases for COMMITS validation and per-post body
# isolation in scripts/task/xs-turn-post.sh. A space-separated COMMITS list is
# one element to the shim, whose commits array then fails validation with a 400 —
# and a 400 is poison in the queue replay, so the turn is parked in queue.rejected.jsonl and
# never sent (measured 2026-11-26: a devin turn lost that way). The script
# refuses that input at exit 2, and this test is what keeps the refusal wired.
#
# No endpoint, token or secrets plane is involved: AGENT_TURNS_TOKEN is a dummy,
# XS_TURNS_URL points at a closed port, so a valid input ends in the queue
# (exit 4) and its queued JSONL line is the proof the commas survived. Case 6 is
# the negative control: the same input against a copy of the script with the
# guard stripped must NOT exit 2, or this test proves nothing. Case 2 is the
# hash shape: the shim's commitRe is `^[0-9a-f]{7,40}$`, lowercase only, so a
# guard that takes [0-9a-fA-F] lets an uppercase hash through to the same 400.
#
# Exit 0 = every case held, 1 = one did not.
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=$ROOT/scripts/task/xs-turn-post.sh
TEMPLATE=$ROOT/scripts/task/xs-turn.jq
TMP=$(mktemp -d "${TMPDIR:-/tmp}/xs-post-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'xs-post-test: FAIL: %s\n' "$*" >&2; exit 1; }

# run_case <name> <script> <commits-value>; prints the exit code, stderr captured
# to $TMP/<name>.err, state dir at $TMP/<name>.state
run_case() {
  local name=$1 script=$2 commits=$3
  local state=$TMP/$name.state
  mkdir -p "$state"
  set +e
  SUBJECT="nixconfig:test" ACTION="test case $name" SOURCE=test \
    COMMITS="$commits" \
    XS_TURN_TEMPLATE="$TEMPLATE" \
    AGENT_TURNS_TOKEN="dummy-token-for-offline-test-0123456789" \
    XS_TURNS_URL="http://127.0.0.1:1" \
    XDG_STATE_HOME="$state" \
    bash "$script" 2>"$TMP/$name.err"
  printf '%s' "$?"
  set -e
}

# 1. the incident input: two hashes separated by a space must be refused at
#    validation time, before anything is queued or sent.
rc=$(run_case bad "$SCRIPT" "abc1234 def5678")
[ "$rc" = 2 ] || fail "space-separated COMMITS exited $rc, expected 2"
grep -q "comma-separated" "$TMP/bad.err" ||
  fail "space-separated COMMITS exit 2 but without the comma-separated reason"

# 2. the shim's hash shape, not a laxer one: `commitRe` in
#    modules/services/agent-turns/shim/validate.go is `^[0-9a-f]{7,40}$`, so an
#    uppercase hash is a 400 there and must be refused here.
rc=$(run_case upper "$SCRIPT" "ABC1234")
[ "$rc" = 2 ] ||
  fail "uppercase COMMITS exited $rc, expected 2 — the shim's commitRe accepts lowercase only"
grep -q "lowercase" "$TMP/upper.err" ||
  fail "uppercase COMMITS exit 2 but without the lowercase reason"

# 3/4/5. valid inputs pass validation: transport then fails against the closed
# port (exit 4) and the body lands in the queue with the commas intact.
check_good() { # <name> <commits-value> <expected-json-array>
  local name=$1 commits=$2 want=$3
  local rc
  rc=$(run_case "$name" "$SCRIPT" "$commits")
  [ "$rc" != 2 ] || fail "$name: valid COMMITS '$commits' was refused at validation"
  local queue=$TMP/$name.state/agent-turns/queue.jsonl
  [ -s "$queue" ] || fail "$name: no queued body to inspect (rc $rc)"
  local got
  got=$(jq -c '.commits' "$queue")
  [ "$got" = "$want" ] || fail "$name: queued commits are $got, expected $want"
}
check_good pair "abc1234,def5678" '["abc1234","def5678"]'
check_good single "abc1234" '["abc1234"]'
check_good empty "" '[]'

# 6. negative control: strip the guard from a copy in a mini-tree (the script
# resolves ROOT two levels up and sources lib/paths.sh from it) and prove the
# bad input is no longer refused — otherwise the cases above cannot detect the
# guard's removal.
MINI=$TMP/mini
mkdir -p "$MINI/scripts/task/lib"
cp "$SCRIPT" "$MINI/scripts/task/xs-turn-post.sh"
cp "$ROOT/scripts/task/lib/paths.sh" "$MINI/scripts/task/lib/paths.sh"
sed -i '/^# COMMITS is a list/,/^fi$/d' "$MINI/scripts/task/xs-turn-post.sh"
! grep -q "comma-separated hashes" "$MINI/scripts/task/xs-turn-post.sh" ||
  fail "the strip did not remove the guard; the negative control is meaningless"
rc=$(run_case stripped "$MINI/scripts/task/xs-turn-post.sh" "abc1234 def5678")
[ "$rc" != 2 ] ||
  fail "the stripped copy still refuses space-separated COMMITS — the test cannot detect the guard's removal"

# 7. two posts that overlap before the shared post lock is released must still
# post their own body files. The parent holds the lock until both children are
# waiting in flock, which is exactly the interleaving that used to make the
# shared last-turn.json the wire body for both posts.
RACE=$TMP/race
mkdir -p "$RACE/bin" "$RACE/captures" "$RACE/state/agent-turns"
: >"$RACE/flock-calls"
: >"$RACE/body-paths"
REAL_FLOCK=$(command -v flock)
cat >"$RACE/bin/curl" <<'STUB'
#!/usr/bin/env bash
data= out=
while [ $# -gt 0 ]; do
  case "$1" in
  --data-binary) data=$2; shift 2 ;;
  -o) out=$2; shift 2 ;;
  *) shift ;;
  esac
done
printf '%s\n' "${data#@}" >>"${RACE_BODY_PATHS:?}"
cp "${data#@}" "${RACE_CAPTURE_DIR:?}/$$.json"
printf '{"id":"frame","client_uuid":"uuid"}\n' >"$out"
printf '201'
STUB
cat >"$RACE/bin/flock" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$$" >>"${RACE_FLOCK_CALLS:?}"
exec "${REAL_FLOCK:?}" "$@"
STUB
chmod +x "$RACE/bin/curl" "$RACE/bin/flock"

race_post() {
  local name=$1
  SUBJECT="nixconfig:race-$name" ACTION="race $name" SOURCE=test \
    XS_TURN_TEMPLATE="$TEMPLATE" \
    AGENT_TURNS_TOKEN="dummy-token-for-offline-test-0123456789" \
    XS_TURNS_URL="http://race.invalid" \
    XDG_STATE_HOME="$RACE/state" \
    RACE_BODY_PATHS="$RACE/body-paths" \
    RACE_CAPTURE_DIR="$RACE/captures" \
    RACE_FLOCK_CALLS="$RACE/flock-calls" \
    REAL_FLOCK="$REAL_FLOCK" \
    PATH="$RACE/bin:$PATH" \
    bash "$SCRIPT" >"$RACE/$name.out" 2>"$RACE/$name.err"
}

exec 8>"$RACE/state/agent-turns/.post.lock"
flock 8
race_post alpha & alpha_pid=$!
race_post beta & beta_pid=$!
for _ in $(seq 1 100); do
  [ "$(wc -l <"$RACE/flock-calls")" -ge 2 ] && break
  sleep 0.02
done
[ "$(wc -l <"$RACE/flock-calls")" -ge 2 ] ||
  fail "both race posts did not reach the lock; the reproduction did not run"
flock -u 8
set +e
wait "$alpha_pid"; alpha_rc=$?
wait "$beta_pid"; beta_rc=$?
set -e
[ "$alpha_rc" = 0 ] || fail "race alpha exited $alpha_rc: $(cat "$RACE/alpha.err")"
[ "$beta_rc" = 0 ] || fail "race beta exited $beta_rc: $(cat "$RACE/beta.err")"
[ "$(sort -u "$RACE/body-paths" | grep -c .)" = 2 ] ||
  fail "concurrent posts used one shared body file: $(cat "$RACE/body-paths")"
subjects=$(jq -rs 'map(.subject) | sort | join(" ")' "$RACE"/captures/*.json)
[ "$subjects" = "nixconfig:race-alpha nixconfig:race-beta" ] ||
  fail "concurrent posts stored the wrong subjects: $subjects"
jq -e '(.subject == "nixconfig:race-alpha") or (.subject == "nixconfig:race-beta")' \
  "$RACE/state/agent-turns/last-turn.json" >/dev/null ||
  fail "last-turn.json is not a valid post-hoc record"

printf 'xs-post-test: PASS: bad input refused at exit 2, valid input queued with commas intact, guard removal detected, concurrent posts kept distinct bodies\n'
