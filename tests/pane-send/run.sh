#!/usr/bin/env bash
# Regression fixture for scripts/task/pane-send.sh — the state-gated pane send.
#
# What it pins, because each is a mistake on record:
#   * only an IDLE pane takes a nudge: BUSY, MODAL and DEAD are refused with exit
#     3 and nothing is typed into them;
#   * a detached session is refused with exit 5, since tmux drops a paste into
#     one without an error;
#   * an IDLE pane is nudged (C-u, named buffer, one Enter, no Escape) and the
#     send is confirmed only by a working line afterwards; a pane that never
#     starts a turn exits 6 "not confirmed".
#
# tmux, hostname and sleep are stubbed on PATH. The real pane-watch.sh does the
# classifying, so the gate is the production classifier, not a copy.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/pane-send.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

roster_host=$(awk '/^\[panes\]/{f=1; next} /^\[/{f=0} f && /^host[[:space:]]*=/{v=$3; gsub(/"/, "", v); print v; exit}' "$repo/inventory.toml")

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
log="$work/tmux-calls"

# Scenario knobs: TMUX_STUB_KIND picks the capture, TMUX_STUB_ATTACHED the
# session_attached answer, TMUX_STUB_WORKS=1 makes the pane start working once
# an Enter has been sent (the marker file), as a real pane would.
cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"${TMUX_STUB_LOG:?}"
marker="${TMUX_STUB_LOG}.sent"
case "${1:-}" in
  list-windows)
    # pane-watch asks for pane rows, pane-nudge for plain window ids.
    if [[ "$*" != *pane_dead* ]]; then echo agents:1
    elif [ "${TMUX_STUB_KIND:-}" = dead ]; then echo 'agents:1.0|nu|1|1'; else echo 'agents:1.0|nu|1|0'; fi
    ;;
  display-message) echo "${TMUX_STUB_ATTACHED:-1}" ;;
  load-buffer) cat >/dev/null ;;
  send-keys) case "$*" in *Enter) : >"$marker" ;; esac ;;
  capture-pane)
    n=$(cat "${TMUX_STUB_LOG}.n" 2>/dev/null || echo 0)
    n=$((n + 1)); printf '%s' "$n" >"${TMUX_STUB_LOG}.n"
    if [ "${TMUX_STUB_WORKS:-0}" = 1 ] && [ -f "$marker" ]; then
      echo "⠋ Thinking · ${n}s (esc twice to interrupt)"
    else
      case "${TMUX_STUB_KIND:-idle}" in
        busy) echo "⠋ Thinking · ${n}s (esc twice to interrupt)" ;;
        modal) printf 'Delete the file?\n  Do you want to proceed? (y/n)\n' ;;
        *) echo '  Add to the current task' ;;
      esac
    fi
    ;;
esac
exit 0
STUB
printf '#!/usr/bin/env bash\necho "${HOSTNAME_STUB:?}"\n' >"$work/bin/hostname"
printf '#!/usr/bin/env bash\nexit 0\n' >"$work/bin/sleep"
chmod +x "$work/bin/tmux" "$work/bin/hostname" "$work/bin/sleep"

send() { # env... -- (runs the script for agents:1)
  local envs=()
  while [ "${1:-}" != "--" ]; do envs+=("$1"); shift; done
  : >"$log"; rm -f "$log.sent" "$log.n"
  out=$(env "${envs[@]}" HOSTNAME_STUB="${HOSTNAME_STUB:-$roster_host}" PATH="$work/bin:$PATH" TMUX_STUB_LOG="$log" \
    TARGET=agents:1 SUBJECT=nixconfig:demo ACTION=act PANE_SEND_CONFIRM_SECS=6 \
    bash "$script" 2>"$work/err")
  rc=$?
}
typed() { grep -qE 'send-keys|paste-buffer|load-buffer' "$log"; }

for kind in busy modal dead; do
  send TMUX_STUB_KIND=$kind --
  if [ $rc -eq 3 ] && grep -qi "$kind" "$work/err" && ! typed; then ok "a $kind pane is refused with exit 3 and nothing is typed"
  else bad "$kind: rc=$rc err=$(cat "$work/err") calls=$(cat "$log")"; fi
done

send TMUX_STUB_ATTACHED=0 --
if [ $rc -eq 5 ] && grep -q detached "$work/err" && ! typed; then ok "a detached session is refused with exit 5"; else bad "detached: rc=$rc err=$(cat "$work/err")"; fi

send TMUX_STUB_WORKS=1 --
if [ $rc -eq 0 ] && grep -q 'confirmed' <<<"$out" && grep -q 'send-keys -t agents:1 Enter' "$log" && ! grep -q Escape "$log"; then
  ok "an IDLE pane is nudged and confirmed by a working line"
else bad "idle+works: rc=$rc out=$out err=$(cat "$work/err")"; fi

send --
if [ $rc -eq 6 ] && grep -q 'not confirmed' "$work/err" && grep -q 'send-keys -t agents:1 Enter' "$log"; then
  ok "an IDLE pane that never starts working exits 6, not confirmed"
else bad "idle+never: rc=$rc err=$(cat "$work/err")"; fi

HOSTNAME_STUB=elsewhere send --
if [ $rc -eq 4 ] && ! typed; then ok "a non-roster host exits 4 and types nothing"; else bad "host guard: rc=$rc"; fi
unset HOSTNAME_STUB

: >"$log"
env PATH="$work/bin:$PATH" TMUX_STUB_LOG="$log" bash "$script" >/dev/null 2>&1; rc=$?
[ $rc -eq 2 ] && [ ! -s "$log" ] && ok "missing TARGET exits 2 before any tmux call" || bad "input validation: rc=$rc"

[ $fail -eq 0 ] && echo "pane-send:test: all cases pass"
exit $fail
