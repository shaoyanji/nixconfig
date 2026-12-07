#!/usr/bin/env bash
# Regression fixture for scripts/task/turns-snapshot.sh — the committed view of
# the agent-turn ledger.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   * the read is the Go client's (`os xs list --limit N --format json`), not a
#     second curl+sops path: the stub records the exact call, and no token is
#     present in the fixture environment at all;
#   * the pin is the sha256 of the sorted frame ids, and `turns[].frame` keeps
#     the xs frame id so a reader can cross-check the store;
#   * an unchanged page does not rewrite the file (the `generated` timestamp
#     would otherwise churn on every run);
#   * a committed frame inside the new window that comes back missing is refused
#     with exit 1 — the ledger is append-only, and a view that loses history
#     mid-window is a different claim;
#   * a committed frame older than the new window may fall out (exit 0);
#   * LIMIT outside 1-200 and a failing client both exit 2, before writing.
#
# The `os` client is stubbed on PATH and OUT points into a temp dir, so the
# fixture touches no network and no checkout.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/turns-snapshot.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }
command -v jq >/dev/null || { echo "fixture: jq is required" >&2; exit 2; }

expected="the snapshot is read through the Go client
the pin is the sha256 of the sorted frame ids
an unchanged page does not rewrite the file
a frame missing inside the window is refused
a frame older than the window may fall out
LIMIT outside 1-200 exits 2
a failing client exits 2 before writing"

fail=0
cases=0
ran=()
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/home"
export HOME="$work/home"
unset AGENT_TURNS_TOKEN AGENT_TURNS_TOKEN_FILE XS_TURNS_URL

cat >"$work/bin/os" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FP_LOG:?}"
case "$*" in
  *"list --limit "*) [ "${FP_FAIL:-0}" = 1 ] && exit 1; cat "${FP_PAGE:?}" ;;
  *) exit 7 ;;
esac
STUB
chmod +x "$work/bin/os"
export FP_LOG="$work/client.log"

page() { # page <file> <ts1:id1> ... newest first
  local file=$1; shift
  local first=1
  printf '{"count":%d,"scanned":%d,"truncated":false,"events":[' "$#" "$#" >"$file"
  for pair in "$@"; do
    ts=${pair%:*}; id=${pair##*:}
    [ "$first" = 1 ] || printf ',' >>"$file"; first=0
    printf '{"id":"%s","ts":"%s","source":"lane","kind":"turn","subject":"nixconfig:%s","action":"landed","rationale":null,"base_commit":null,"branch":null,"files_changed":["a.go"],"commits":[],"claims":["tools/os"],"outcome":"done","_frame":"%s"}' \
      "$id" "$ts" "${id:0:6}" "frame-$id" >>"$file"
  done
  printf ']}' >>"$file"
}

run() { # run [args...]
  out=$(PATH="$work/bin:$PATH" FP_PAGE="$work/page.json" OUT="$work/turns.json" \
    bash "$script" "$@" 2>"$work/err")
  rc=$?
  err=$(cat "$work/err")
}

# --- write, then unchanged ----------------------------------------------------
page "$work/page.json" \
  "2026-12-05T14:00:00Z:aaaaaaaa-1111-4111-8111-111111111111" \
  "2026-12-05T12:00:00Z:bbbbbbbb-2222-4222-8222-222222222222"
run
cases=$((cases + 1)); ran+=("the snapshot is read through the Go client")
if [ "$rc" -eq 0 ] && grep -q 'list --limit 200 --format json' "$FP_LOG"; then
  ok "the snapshot is read through the Go client"
else bad "the snapshot is read through the Go client: rc=$rc log=$(tr '\n' '|' <"$FP_LOG") err=$err"; fi

cases=$((cases + 1)); ran+=("the pin is the sha256 of the sorted frame ids")
want=$(jq -r '.turns[].id' "$work/turns.json" | sort | sha256sum | cut -d' ' -f1)
got=$(jq -r '.pin' "$work/turns.json" 2>/dev/null)
if [ "$got" = "$want" ] && [ "$(jq -r '.count' "$work/turns.json")" = 2 ] \
  && [ "$(jq -r '.turns[0].frame' "$work/turns.json")" = "frame-aaaaaaaa-1111-4111-8111-111111111111" ]; then
  ok "the pin is the sha256 of the sorted frame ids"
else bad "pin/count/frame: pin=$got want=$want count=$(jq -r '.count' "$work/turns.json" 2>/dev/null)"; fi

before=$(sha256sum "$work/turns.json" | cut -d' ' -f1)
run
cases=$((cases + 1)); ran+=("an unchanged page does not rewrite the file")
if [ "$rc" -eq 0 ] && grep -q 'unchanged' <<<"$out" \
  && [ "$(sha256sum "$work/turns.json" | cut -d' ' -f1)" = "$before" ]; then
  ok "an unchanged page does not rewrite the file"
else bad "unchanged run rc=$rc out=$out"; fi

# --- a missing frame inside the window is refused ----------------------------
jq -n --argjson turns '[{"id":"cccccccc-3333-4333-8333-333333333333","ts":"2026-12-05T13:00:00Z","frame":"f"}]' \
  '{generated:"2026-12-05T00:00:00Z",count:1,pin:"x",turns:$turns}' >"$work/turns.json"
run
cases=$((cases + 1)); ran+=("a frame missing inside the window is refused")
if [ "$rc" -eq 1 ] && grep -q 'refusing' <<<"$err"; then
  ok "a frame missing inside the window is refused"
else bad "missing-inside-window rc=$rc err=$err"; fi

# --- a frame older than the window may fall out ------------------------------
jq -n --argjson turns '[{"id":"dddddddd-4444-4444-8444-444444444444","ts":"2026-12-01T00:00:00Z","frame":"f"}]' \
  '{generated:"2026-12-01T00:00:00Z",count:1,pin:"x",turns:$turns}' >"$work/turns.json"
run
cases=$((cases + 1)); ran+=("a frame older than the window may fall out")
if [ "$rc" -eq 0 ] && [ "$(jq -r '.count' "$work/turns.json")" = 2 ]; then
  ok "a frame older than the window may fall out"
else bad "old-frame fall-out rc=$rc err=$err"; fi

# --- preflight exit codes ----------------------------------------------------
out=$(PATH="$work/bin:$PATH" FP_PAGE="$work/page.json" LIMIT=0 OUT="$work/turns.json" \
  bash "$script" 2>"$work/err")
rc=$?
err=$(cat "$work/err")
cases=$((cases + 1)); ran+=("LIMIT outside 1-200 exits 2")
if [ "$rc" -eq 2 ]; then ok "LIMIT outside 1-200 exits 2"
else bad "LIMIT out of range rc=$rc err=$err"; fi

run_one() { # run with FP_FAIL=1
  out=$(PATH="$work/bin:$PATH" FP_PAGE="$work/page.json" FP_FAIL=1 OUT="$work/none.json" \
    bash "$script" 2>"$work/err")
  rc=$?
  err=$(cat "$work/err")
}
run_one
cases=$((cases + 1)); ran+=("a failing client exits 2 before writing")
if [ "$rc" -eq 2 ] && [ ! -e "$work/none.json" ]; then
  ok "a failing client exits 2 before writing"
else bad "failing client rc=$rc file=$([ -e "$work/none.json" ] && echo written)"; fi

# --- coverage both ways ------------------------------------------------------
missing=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  found=0
  for r in "${ran[@]}"; do [ "$r" = "$line" ] && found=1 && break; done
  [ "$found" = 1 ] || { bad "case not run: $line"; missing=1; }
done <<<"$expected"
[ "$missing" = 0 ] && { cases=$((cases+1)); ok "every declared case ran"; }

echo "turns-snapshot fixture: $cases cases"
[ "$fail" = 0 ] && { echo "fixture: PASS"; exit 0; }
echo "fixture: FAIL"
exit 1
