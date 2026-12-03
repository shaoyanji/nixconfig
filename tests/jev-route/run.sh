#!/usr/bin/env bash
# Regression fixture for scripts/task/jev-route.sh — the hosted-TypeSafe HTTP
# fallback when jev-decide is absent, and the gating a caller trusts.
#
# The gap it closes: the fallback landed 2026-12-03 (delphi carries no
# jev-decide binary) with only a live proof — nothing pinned the response
# parsing, the margin arithmetic, or the exit-code contract offline:
#   * 0 — selected (probability and margin clear MIN_P/MIN_M)
#   * 2 — needs_review (the row still prints; the gate answers low confidence)
#   * 1 — transport failure, malformed JSON, no answer row
# and the jev-decide binary path must stay first and unchanged when present.
#
# curl and jev-decide are stubbed in a temp bin dir; PATH is narrowed so the
# fixture is host-independent. jq/mktemp/awk/cut need /usr/bin + /bin only.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/jev-route.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
stub="$tmp/bin"
mkdir -p "$stub"

# A canned TypeSafe answer: choice + probabilities object, tunable per case.
answer() { # answer CHOICE P1 P2 — emits the hosted API's shape
  cat <<JSON
{"answers":{"category":{"choice":"$1","probabilities":{"$1":$2,"flake-change":$3,"task-change":0.01}}}}
JSON
}

bashbin=$(command -v bash)
printf '#!%s\n' "$bashbin" > "$stub/curl"
cat >> "$stub/curl" <<'SH'
# behaviour from JEV_FIXTURE: ok-high | ok-low | transport | malformed
case "${JEV_FIXTURE:-ok-high}" in
  ok-high)    cat "$JEV_FIXTURE_DIR/high.json" ;;
  ok-low)     cat "$JEV_FIXTURE_DIR/low.json" ;;
  transport)  exit 7 ;;
  malformed)  printf 'not json' ;;
esac
SH
chmod +x "$stub/curl"

answer host-change 0.9 0.05 > "$tmp/high.json"
answer chain-change 0.5 0.4  > "$tmp/low.json"

# jev-decide stub for the binary-path case: emits the wrapper's own shape.
mkdir -p "$tmp/bin2"
cp "$stub/curl" "$tmp/bin2/curl"
printf '#!%s\n' "$bashbin" > "$tmp/bin2/jev-decide"
cat >> "$tmp/bin2/jev-decide" <<'SH'
cat >/dev/null  # drain stdin
printf '{"decisions":{"category":{"value":"chain-change","probability":0.91,"margin":0.5,"status":"selected"}}}'
SH
chmod +x "$tmp/bin2/jev-decide"

# NixOS carries no /usr/bin bash or jq, so a narrowed PATH must be built, not
# assumed: symlink every tool the script needs beside the stubs.
for tool in jq mktemp cat awk cut dirname rm; do
  src=$(command -v "$tool") || { echo "fixture: no $tool on PATH" >&2; exit 2; }
  ln -s "$src" "$stub/$tool"
  ln -s "$src" "$tmp/bin2/$tool" 2>/dev/null || true
done
fail=0
run() { # run NAME BINPATH ENV... — stdin sentence, controlled PATH, print rc
  local name="$1" binpath="$2"; shift 2
  out=$(printf 'edit a host file' | env -i PATH="$binpath" HOME="$tmp" JEV_FIXTURE_DIR="$tmp" TYPESAFE_API_KEY=fixture "$@" "$bashbin" "$script" 2>/dev/null)
  rc=$?
}

check() { # check NAME WANT_RC WANT_PREFIX
  local name="$1" want_rc="$2" want_pfx="$3"
  if [ "$rc" -ne "$want_rc" ]; then
    echo "FAIL $name: rc $rc != $want_rc (out: $out)" >&2; fail=1; return
  fi
  case "$out" in
    "$want_pfx"*) echo "ok   $name" ;;
    *) echo "FAIL $name: row '$out' missing prefix '$want_pfx'" >&2; fail=1 ;;
  esac
}

export TYPESAFE_API_KEY=fixture

# binary path first, unchanged: jev-decide present, its row passes through
run binary "$tmp/bin2"
check binary-path 0 'chain-change|0.91|0.5'

# fallback, high confidence: margin = 0.9 - 0.05 = 0.85
run high "$stub" JEV_FIXTURE=ok-high
check fallback-selected 0 'host-change|0.9|0.85'

# fallback, low confidence: 0.5 < MIN_P 0.8, margin 0.1 < MIN_M — needs_review
run low "$stub" JEV_FIXTURE=ok-low
check fallback-review 2 'chain-change|0.5|0.1'

# transport failure is exit 1, never a label
run transport "$stub" JEV_FIXTURE=transport
check fallback-transport 1 ''

# malformed JSON is exit 1, never a label
run malformed "$stub" JEV_FIXTURE=malformed
check fallback-malformed 1 ''

[ "$fail" -eq 0 ] && echo "jev-route fixture: all cases pass"
exit "$fail"
