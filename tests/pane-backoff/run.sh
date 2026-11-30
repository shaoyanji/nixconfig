#!/usr/bin/env bash
# Regression fixture for scripts/task/pane-backoff.sh — the backoff state file is
# shared state, so creation, migration, act and reset must be serialized while
# due/status must stay read-only when no migration is needed.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/pane-backoff.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

fail() { echo "pane-backoff:test: FAIL: $*" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

run_backoff() { # <state> <args...>
  local state=$1
  shift
  PANE_BACKOFF_STATE="$state" bash "$script" "$@"
}

# A stable file is not rewritten by the read-only operations: the migration is
# conditional now, and write_state's atomic rename would otherwise change the inode.
state="$work/stable.json"
printf '{}\n' >"$state"
before=$(stat -c %i "$state")
run_backoff "$state" due agents:9 >/dev/null
run_backoff "$state" status >/dev/null
after=$(stat -c %i "$state")
[ "$before" = "$after" ] || fail "due/status rewrote a stable state file (inode $before -> $after)"

# A legacy dotted key still migrates exactly once, keeping the higher level.
state="$work/migrate.json"
printf '%s\n' '{"agents:2.0":{"level":2,"last":1},"agents:2":{"level":1,"last":2}}' >"$state"
run_backoff "$state" due agents:2.0 >/dev/null
[ "$(jq -r '."agents:2".level' "$state")" = 2 ] || fail "migration did not keep the higher dotted-key level"
jq -e 'has("agents:2.0") | not' "$state" >/dev/null || fail "migration left the dotted key behind"
before=$(stat -c %i "$state")
run_backoff "$state" status >/dev/null
after=$(stat -c %i "$state")
[ "$before" = "$after" ] || fail "status rewrote the file after migration was already complete"

# Three concurrent acts must serialize their read-modify-write critical sections.
# The jq shim slows the level read so an unlocked implementation reliably overlaps
# its reads and collapses the result to level 1; the locked implementation reaches 3.
bin="$work/bin"
mkdir -p "$bin"
real_jq=$(command -v jq)
cat >"$bin/jq" <<'STUB'
#!/usr/bin/env bash
if printf '%s' "$*" | grep -qF '.[$p].level // 0'; then
  sleep 0.1
fi
exec "${REAL_JQ:?}" "$@"
STUB
chmod +x "$bin/jq"
state="$work/race.json"
printf '{}\n' >"$state"
race_act() {
  local n=$1
  PANE_BACKOFF_STATE="$state" REAL_JQ="$real_jq" PATH="$bin:$PATH" \
    bash "$script" act agents:2 >"$work/race.$n.out" 2>"$work/race.$n.err"
}
race_act 1 & p1=$!
race_act 2 & p2=$!
race_act 3 & p3=$!
set +e
wait "$p1"; r1=$?
wait "$p2"; r2=$?
wait "$p3"; r3=$?
set -e
[ "$r1" = 0 ] || fail "race act 1 exited $r1: $(cat "$work/race.1.err")"
[ "$r2" = 0 ] || fail "race act 2 exited $r2: $(cat "$work/race.2.err")"
[ "$r3" = 0 ] || fail "race act 3 exited $r3: $(cat "$work/race.3.err")"
[ "$(jq -r '."agents:2".level' "$state")" = 3 ] ||
  fail "three concurrent acts ended at level $(jq -r '."agents:2".level' "$state"), want 3"
levels=$(sed -n 's/.*level=\([0-9][0-9]*\).*/\1/p' "$work"/race.*.out | sort -n | tr -d '\n')
[ "$levels" = 123 ] || fail "concurrent act outputs climbed '$levels', want 123"

run_backoff "$state" reset agents:2 >/dev/null
jq -e 'has("agents:2") | not' "$state" >/dev/null || fail "reset left the pane in the state file"

echo "pane-backoff:test: all cases pass"
