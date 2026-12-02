#!/usr/bin/env bash
# Regression fixture for scripts/task/xs-turn-list.sh and the go-task wiring in
# agents:xs:list. The shim stub answers one event only when the exact subject
# arrives in the URL query, so a dropped SUBJECT is a zero-row read, never a
# pass by coincidence. No tailnet, token, secret, or real xs write is involved.
#
# Exit: 0 environment, positional and task forms all carry SUBJECT; 1 one does
# not; 2 the fixture cannot run.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(CDPATH='' cd -- "$here/../.." && pwd)
script=$repo/scripts/task/xs-turn-list.sh
[ -f "$script" ] || { echo "xs-list-test: $script missing" >&2; exit 2; }
command -v jq >/dev/null || { echo "xs-list-test: jq is required" >&2; exit 2; }
command -v task >/dev/null || { echo "xs-list-test: task is required" >&2; exit 2; }

fail() { printf 'xs-list-test: FAIL: %s\n' "$*" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/xs-list-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat >"$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
url=${@: -1}
printf '%s\n' "$url" >>"${XS_LIST_URL_LOG:?}"
event='{"id":"11111111-1111-4111-8111-111111111111","ts":"2026-12-01T11:55:00Z","source":"fixture","kind":"turn","subject":"nixconfig:exact","action":"fixture row","rationale":null,"base_commit":null,"branch":null,"files_changed":[],"commits":[],"claims":[],"outcome":"done","_frame":"03fixture000000000000000000"}'
# One lane, two sources, newest first: fixture-owner claimed it, xs-reap closed it.
close='{"id":"22222222-2222-4222-8222-222222222222","ts":"2026-12-01T12:00:00Z","source":"xs-reap","kind":"turn","subject":"nixconfig:cross","action":"reaped: abandoned 90m","rationale":null,"base_commit":null,"branch":null,"files_changed":[],"commits":[],"claims":[],"outcome":"done","_frame":"03fixtureclose000000000000"}'
claim='{"id":"33333333-3333-4333-8333-333333333333","ts":"2026-12-01T11:00:00Z","source":"fixture-owner","kind":"turn","subject":"nixconfig:cross","action":"gate sweep; report","rationale":null,"base_commit":null,"branch":null,"files_changed":[],"commits":[],"claims":[],"outcome":"in_progress","_frame":"03fixtureclaim000000000000"}'
case $url in
*subject=nixconfig%3Aexact*)
  printf '{"count":1,"scanned":2000,"truncated":true,"events":[%s]}\n' "$event"
  ;;
*subject=nixconfig%3Across*)
  printf '{"count":2,"scanned":2000,"truncated":true,"events":[%s,%s]}\n' "$close" "$claim"
  ;;
*)
  printf '{"count":0,"scanned":2000,"truncated":true,"events":[]}\n'
  ;;
esac
STUB
chmod +x "$work/bin/curl"
: >"$work/urls"

run_read() { # <mode>; prints the rendered model JSON on stdout
  local mode=$1
  shift
  case $mode in
  env)
    env PATH="$work/bin:$PATH" XS_LIST_URL_LOG="$work/urls" \
      AGENT_TURNS_TOKEN=dummy-token-for-offline-test-0123456789 \
      XS_TURNS_URL=http://fixture.invalid \
      SUBJECT=nixconfig:exact FORMAT=json LIMIT=5 \
      bash "$script" 2>"$work/$mode.err"
    ;;
  argv)
    env PATH="$work/bin:$PATH" XS_LIST_URL_LOG="$work/urls" \
      AGENT_TURNS_TOKEN=dummy-token-for-offline-test-0123456789 \
      XS_TURNS_URL=http://fixture.invalid \
      bash "$script" SUBJECT=nixconfig:exact FORMAT=json LIMIT=5 2>"$work/$mode.err"
    ;;
  task)
    env PATH="$work/bin:$PATH" XS_LIST_URL_LOG="$work/urls" \
      AGENT_TURNS_TOKEN=dummy-token-for-offline-test-0123456789 \
      XS_TURNS_URL=http://fixture.invalid \
      task agents:xs:list SUBJECT=nixconfig:exact FORMAT=json LIMIT=5 2>"$work/$mode.err"
    ;;
  esac
}

check_mode() {
  local mode=$1 model
  model=$(run_read "$mode") || fail "$mode: reader exited nonzero: $(cat "$work/$mode.err")"
  jq -e '.q.subject == "nixconfig:exact"' <<<"$model" >/dev/null ||
    fail "$mode: q.subject is $(jq -r '.q.subject' <<<"$model"), not nixconfig:exact"
  jq -e '.matched == 1 and (.turns | length == 1) and .turns[0].subj == "nixconfig:exact"' <<<"$model" >/dev/null ||
    fail "$mode: exact subject did not reach the endpoint query; model $(jq -c '{q,matched,turns}' <<<"$model")"
  grep -q 'subject=nixconfig%3Aexact' "$work/urls" ||
    fail "$mode: no stubbed endpoint URL carries subject=nixconfig%3Aexact"
  : >"$work/urls"
  printf 'ok %s\n' "$mode"
}

check_mode env
check_mode argv
check_mode task

# A lane's close is often posted by another agent, so liveness must read every
# source: filtering the events by SOURCE (instead of the display rows only) left
# the closed lane reading `in_progress` for seven days and the owner re-issued the
# same order each tick (measured 2026-12-02, an xs-reap close invisible to the
# owner's own read).
check_cross_source() {
  local model
  : >"$work/urls"
  model=$(env PATH="$work/bin:$PATH" XS_LIST_URL_LOG="$work/urls" \
    AGENT_TURNS_TOKEN=dummy-token-for-offline-test-0123456789 \
    XS_TURNS_URL=http://fixture.invalid \
    SUBJECT=nixconfig:cross SOURCE=fixture-owner FORMAT=json LIMIT=5 \
    bash "$script" 2>"$work/cross.err") ||
    fail "cross-source: reader exited nonzero: $(cat "$work/cross.err")"
  jq -e '(.live | length) == 0 and .verdict.state == "clear"' <<<"$model" >/dev/null ||
    fail "cross-source: a done from xs-reap did not resolve the lane; model $(jq -c '{live,verdict}' <<<"$model")"
  jq -e '.matched == 1 and (.turns | length) == 1 and .turns[0].src == "fixture-owner"' <<<"$model" >/dev/null ||
    fail "cross-source: SOURCE must still narrow the displayed rows to one fixture-owner turn; model $(jq -c '{matched,turns}' <<<"$model")"
  ! grep -q 'source=' "$work/urls" ||
    fail "cross-source: SOURCE reached the endpoint query; the liveness rule cannot see a close from another source"
  printf 'ok cross-source\n'
}

check_cross_source

set +e
env PATH="$work/bin:$PATH" XS_LIST_URL_LOG="$work/urls" \
  AGENT_TURNS_TOKEN=dummy-token-for-offline-test-0123456789 \
  XS_TURNS_URL=http://fixture.invalid \
  bash "$script" SUBJECT=nixconfig:exact BOGUS=x FORMAT=json 2>"$work/bogus.err"
rc=$?
set -e
[ "$rc" = 2 ] || fail "unknown positional argument exited $rc, expected 2"
grep -q 'unknown argument' "$work/bogus.err" ||
  fail "unknown positional argument did not name the input error"

printf 'xs-list-test: PASS: env, positional and task forms carry SUBJECT; a cross-source close resolves the lane; unknown positional input exits 2\n'
