#!/usr/bin/env bash
# Regression fixture for scripts/task/agents-tmux.sh — the lane map by name.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   * `list` shows every pane of every session, not the active pane of each
#     window, and SESSION= narrows it;
#   * `show` resolves a name inside SESSION=, and a name that lives in two
#     sessions is refused until SESSION says which (the old lookup took the
#     first match and tailed the wrong lane);
#   * the socket dir comes from `id -u`, or TMUX_TMPDIR when the caller set one,
#     never a hardcoded uid;
#   * a host that is not the roster host exits 2 with a named message, and a
#     missing tmux server is one line at exit 0.
#
# tmux, id and hostname are stubbed on PATH, so the fixture cannot touch a
# live session.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/agents-tmux.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

roster_host=$(awk '/^\[panes\]/{f=1; next} /^\[/{f=0} f && /^host[[:space:]]*=/{v=$3; gsub(/"/, "", v); print v; exit}' "$repo/inventory.toml")
[ -n "$roster_host" ] || { echo "fixture: no [panes] host in inventory.toml" >&2; exit 2; }

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
log="$work/tmux-calls"

# Two sessions, one name (`freebuff`) in both, one title-only lane.
cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
printf 'TMUX_TMPDIR=%s %s\n' "${TMUX_TMPDIR:-unset}" "$*" >>"${TMUX_STUB_LOG:?}"
[ "${TMUX_STUB_NOSERVER:-0}" = 1 ] && exit 1
case "${1:-}" in
  list-sessions) echo "agents: 2 windows" ;;
  list-panes)
    printf '%s\n' \
      'agents|1|0|%1|freebuff|nu|freebuff' \
      'agents|2|0|%2|devin-local|devin|~> hermes' \
      'agents|2|1|%3|devin-local|bash|' \
      'spare|1|0|%4|freebuff|nu|freebuff'
    ;;
  capture-pane) printf 'tail of %s\n' "${*: -1}" ;;
esac
exit 0
STUB
cat >"$work/bin/id" <<'STUB'
#!/usr/bin/env bash
echo 4242
STUB
cat >"$work/bin/hostname" <<'STUB'
#!/usr/bin/env bash
echo "${HOSTNAME_STUB:?}"
STUB
chmod +x "$work/bin/tmux" "$work/bin/id" "$work/bin/hostname"

run() { # env... -- args...
  local envs=()
  while [ "${1:-}" != "--" ]; do envs+=("$1"); shift; done
  shift
  : >"$log"
  out=$(env "${envs[@]}" HOSTNAME_STUB="$roster_host" PATH="$work/bin:$PATH" TMUX_STUB_LOG="$log" \
    bash "$script" "$@" 2>"$work/err")
  rc=$?
}

# --- list: every pane, every session ----------------------------------------------
run -- list
n=$(grep -c '^[a-z]*:[0-9]*\.[0-9]*  %' <<<"$out")
if [ $rc -eq 0 ] && [ "$n" -eq 4 ]; then ok "list shows all four panes across both sessions"; else bad "list: rc=$rc rows=$n out=$out"; fi
grep -q 'agents:2.1  %3' <<<"$out" && ok "list includes the non-active pane" || bad "inactive pane missing: $out"

run SESSION=spare -- list
if [ $rc -eq 0 ] && [ "$(grep -c '^spare:' <<<"$out")" -eq 1 ] && ! grep -q '^agents:' <<<"$out"; then
  ok "SESSION= narrows list to one session"
else bad "SESSION list: $out"; fi

# --- show: by name, SESSION-aware ---------------------------------------------------
run SESSION=spare -- show freebuff 5
if [ $rc -eq 0 ] && grep -q 'tail of %4' <<<"$out" && grep -q 'capture-pane -p -S -5 -t %4' "$log"; then
  ok "show resolves a name inside SESSION="
else bad "show SESSION: rc=$rc out=$out"; fi

run -- show freebuff
if [ $rc -eq 2 ] && grep -q 'several sessions' "$work/err" && grep -q 'SESSION=' "$work/err" && ! grep -q capture-pane "$log"; then
  ok "a name in two sessions is refused until SESSION= says which"
else bad "collision: rc=$rc err=$(cat "$work/err")"; fi

run -- show hermes
if [ $rc -eq 0 ] && grep -q 'tail of %2' <<<"$out"; then ok "a pane_title with the ~> prefix resolves"; else bad "title lookup: rc=$rc out=$out"; fi

run -- show nosuch
if [ $rc -eq 2 ] && grep -q "no pane named or titled 'nosuch'" "$work/err"; then ok "an unknown name exits 2, named"; else bad "unknown: rc=$rc"; fi

# --- socket dir ---------------------------------------------------------------------
run -u TMUX_TMPDIR -- list
grep -q 'TMUX_TMPDIR=/run/user/4242 ' "$log" && ok "socket dir derives from id -u" || bad "socket dir: $(head -1 "$log")"
run TMUX_TMPDIR=/tmp/custom-sock -- list
grep -q 'TMUX_TMPDIR=/tmp/custom-sock ' "$log" && ok "an exported TMUX_TMPDIR is preserved" || bad "TMUX_TMPDIR override: $(head -1 "$log")"
grep -q '/run/user/1000' "$script" && bad "a hardcoded uid is back" || ok "no hardcoded /run/user/1000"

# --- guards -------------------------------------------------------------------------
: >"$log"
out=$(env HOSTNAME_STUB=not-the-roster-host PATH="$work/bin:$PATH" TMUX_STUB_LOG="$log" bash "$script" list 2>"$work/err"); rc=$?
if [ $rc -eq 2 ] && grep -q "belongs to $roster_host, this is not-the-roster-host" "$work/err" && [ ! -s "$log" ]; then
  ok "a non-roster host exits 2 with a named message before any tmux call"
else bad "host guard: rc=$rc err=$(cat "$work/err")"; fi

run TMUX_STUB_NOSERVER=1 -- list
if [ $rc -eq 0 ] && grep -q 'no tmux server' <<<"$out"; then ok "no tmux server is one line at exit 0"; else bad "no server: rc=$rc out=$out"; fi

[ $fail -eq 0 ] && echo "agents-tmux:test: all cases pass"
exit $fail
