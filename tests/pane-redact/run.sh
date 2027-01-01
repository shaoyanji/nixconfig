#!/usr/bin/env bash
# Regression fixture for scripts/task/lib/pane-redact.sh — the filter every
# pane capture path (agents-tmux show, pane-watch, pane-poll) shares so that a
# pane showing decrypted values never propagates into an agent transcript.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   * exact leaf values from the sops-decrypted files redact literally —
#     including nested keys and a multi-line block — because the 2026-12-05
#     incident was decrypted values printed into a pane and then a transcript;
#   * values shorter than 8 characters are NOT redacted: a short common word
#     masked across every capture would damage classification input for no
#     secrecy win, since short strings are ungreppable as exact values anyway;
#   * token shapes (age secret keys, sk-, GitHub, Telegram, Slack, JWT) redact
#     even when no secrets file decrypts — degradation loses the exact values,
#     never the shapes, and never hard-fails the monitoring scripts;
#   * agent TUI marker lines and ordinary prose pass byte-identical, or the
#     pane-watch classification built on those markers goes blind;
#   * `agents-tmux.sh show` — the path an agent actually reads a pane through —
#     emits redacted output against a stub tmux.
#
# sops and tmux are stubbed on PATH, so the fixture never touches a real secret
# or a live pane.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
lib="$repo/scripts/task/lib/pane-redact.sh"
[ -f "$lib" ] || { echo "fixture: $lib missing" >&2; exit 2; }

expected="an exact top-level secret value is redacted
a nested secret value is redacted
a short value under 8 characters is preserved
a multi-line secret block is redacted
ordinary prose passes byte-identical
an age secret key shape is redacted
an OpenAI token shape is redacted
a GitHub token shape is redacted
a Telegram bot token shape is redacted
a Slack token shape is redacted
a JWT shape is redacted
shapes redact when no secrets file decrypts
exact values pass in degraded mode and the warning is honest
agent TUI marker lines survive byte-identical
agents-tmux show emits redacted capture
agents-tmux show preserves prose in capture"

fail=0
cases=0
ran=()

pass() { printf 'ok %d - %s\n' "$cases" "$1"; }
bad() { printf 'not ok %d - %s\n' "$cases" "$1" >&2; fail=1; }
check() {
  cases=$((cases + 1))
  ran+=("$1")
  shift
  if "$@"; then pass "${ran[-1]}"; else bad "${ran[-1]}"; fi
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# Stub sops: answers fixture json whatever the arguments, so no real secret is
# ever decrypted. The values are fixture strings, not credentials.
cat >"$work/bin/sops" <<'EOF'
#!/usr/bin/env bash
cat <<'JSON'
{"alpha":"fixture-alpha-token-0001","nested":{"beta":"fixture-beta-token-0002"},"short":"tiny","pem":"-----BEGIN FIXTURE-----\nfixture pem body line\n-----END FIXTURE-----"}
JSON
EOF
chmod +x "$work/bin/sops"

command -v jq >/dev/null || { echo "fixture: jq missing" >&2; exit 2; }

# shellcheck disable=SC1090
. "$lib"

masked() { printf '%s' "$1" | pane_redact | grep -qF '[REDACTED]'; }
unmasked() { printf '%s' "$1" | pane_redact | grep -qF "$1"; }
exact() { [ "$(printf '%s' "$1" | pane_redact)" = "$1" ]; }

redacted_and_masked() {
  # $1 secret that must vanish, $2 haystack
  out=$(printf '%s' "$2" | pane_redact)
  grep -qF '[REDACTED]' <<<"$out" && ! grep -qF "$1" <<<"$out"
}

export PATH="$work/bin:$PATH"
pane_redact_init

check "an exact top-level secret value is redacted" \
  redacted_and_masked "fixture-alpha-token-0001" "the pane shows fixture-alpha-token-0001 in plain view"

check "a nested secret value is redacted" \
  redacted_and_masked "fixture-beta-token-0002" "deep output fixture-beta-token-0002 here"

check "a short value under 8 characters is preserved" \
  exact "tiny tiny tiny"

multiline_redacted() {
  local in="head
-----BEGIN FIXTURE-----
fixture pem body line
-----END FIXTURE-----
tail"
  redacted_and_masked "fixture pem body line" "$in"
}

check "a multi-line secret block is redacted" multiline_redacted

check "ordinary prose passes byte-identical" \
  exact "the steward reads twelve panes and posts one ledger row"

check "an age secret key shape is redacted" \
  masked "key AGE-SECRET-KEY-1QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ end"

check "an OpenAI token shape is redacted" \
  masked "sk-projFixtur3fixtur3fixtur3fix"

check "a GitHub token shape is redacted" \
  masked "ghp_fixturefixturefixturefixturefixture1"

check "a Telegram bot token shape is redacted" \
  masked "123456789:AAfffffffffffffffffffffffffffffffff"

check "a Slack token shape is redacted" \
  masked "xoxb-fixture-fixture-fixture"

check "a JWT shape is redacted" \
  masked "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJmaXh0dXJlIn0.fixturefixturefixture"

# Degraded mode: a root with no secrets files — shapes still redact, exact
# values pass (documented degradation), the warning reaches stderr, nothing
# crashes. Run in-process with the loaded state reset, then restored.
mkdir -p "$work/empty"

degrade_begin() {
  SAVED_VALUES=("${PANE_REDACT_VALUES[@]}")
  PANE_REDACT_VALUES=()
  PANE_REDACT_READY=0
  NIXCONFIG_ROOT="$work/empty" pane_redact_init 2>"$work/degraded.err"
}
degrade_end() {
  PANE_REDACT_VALUES=("${SAVED_VALUES[@]}")
  PANE_REDACT_READY=1
}

degraded_shapes() {
  degrade_begin
  printf %s "sk-projFixtur3fixtur3fixtur3fix" | pane_redact | grep -qF '[REDACTED]'
  local rc=$?
  degrade_end
  return "$rc"
}

degraded_exact_passes() {
  degrade_begin
  [ "$(printf %s "fixture-alpha-token-0001" | pane_redact)" = "fixture-alpha-token-0001" ] && [ -s "$work/degraded.err" ]
  local rc=$?
  degrade_end
  return "$rc"
}

check "shapes redact when no secrets file decrypts" degraded_shapes

check "exact values pass in degraded mode and the warning is honest" degraded_exact_passes

check "agent TUI marker lines survive byte-identical" \
  exact "working... 12s
Enter a coding task
Add to the current task"

# Integration: agents-tmux show through a stub tmux. resolve needs one
# list-windows row; capture-pane answers the seeded capture.
cat >"$work/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  list-panes) printf '0|0|0|%%0|fixpane|bash|~> fixpane\n' ;;
  capture-pane) printf 'lane output fixture-alpha-token-0001 trailing\nplain second line\n' ;;
  list-sessions) printf '0 (1 windows)\n' ;;
esac
EOF
chmod +x "$work/bin/tmux"

check "agents-tmux show emits redacted capture" \
  bash -c '
    out=$("'"$repo"'/scripts/task/agents-tmux.sh" show fixpane 2>/dev/null)
    grep -qF "[REDACTED]" <<<"$out" && ! grep -qF "fixture-alpha-token-0001" <<<"$out"
  '

check "agents-tmux show preserves prose in capture" \
  bash -c '
    out=$("'"$repo"'/scripts/task/agents-tmux.sh" show fixpane 2>/dev/null)
    grep -qF "plain second line" <<<"$out"
  '

# Coverage both ways: every expected case ran, every ran case was expected.
if [ "$fail" = 0 ]; then
  for c in "${ran[@]}"; do
    grep -qF "$c" <<<"$expected" || { echo "fixture: unlisted case ran: $c" >&2; fail=1; }
  done
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf '%s\n' "${ran[@]}" | grep -qF "$line" || { echo "fixture: listed case never ran: $line" >&2; fail=1; }
  done <<<"$expected"
fi

[ "$fail" = 0 ] && echo "pane-redact fixture: $cases cases, all held"
exit "$fail"
