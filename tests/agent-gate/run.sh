#!/usr/bin/env bash
# Regression fixture for scripts/task/lib/agent-gate.sh, the refusal that keeps
# agents off power and deploy tasks (flake/policies.nix#side-effect-tasks-source-the-gate).
#
# What it pins:
#   * no TTY refuses (exit 4), because a gateway tool shell and cron have none;
#   * HERMES_SUPERVISED_CHILD refuses even when a TTY is forced;
#   * quiet hours 02:30-05:30 refuse, AGENT_GATE_QUIET_OK=1 overrides only that;
#   * a person (forced TTY) outside quiet hours is allowed;
#   * the refusal names the exact human command and starts the STOP line;
#   * the test seams do nothing unless AGENT_GATE_TEST=1.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/lib/agent-gate.sh"
[ -f "$gate" ] || { echo "fixture: $gate missing" >&2; exit 2; }

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cmd="task infra:wol:eisen"

# run <env assignments...>: the gate runs with a clean marker environment and a
# non-TTY stdin (the fixture's own), so only the assignments given decide.
run() {
  env -u HERMES_SUPERVISED_CHILD -u AGENT_GATE_TEST -u AGENT_GATE_FORCE_TTY \
    -u AGENT_GATE_NOW_HHMM -u AGENT_GATE_QUIET_OK "$@" \
    bash "$gate" infra:wol:eisen "$cmd" </dev/null >"$work/out" 2>"$work/err"
  return $?
}

run; rc=$?
[ $rc -eq 4 ] && ok "no TTY refuses with exit 4" || bad "no TTY: rc=$rc want 4"

run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200; rc=$?
[ $rc -eq 0 ] && ok "forced TTY at 12:00 is allowed" || bad "forced TTY at 12:00: rc=$rc want 0"

run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200 HERMES_SUPERVISED_CHILD=1; rc=$?
[ $rc -eq 4 ] && ok "HERMES_SUPERVISED_CHILD=1 refuses even with a TTY" || bad "supervised child: rc=$rc want 4"

run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=0310; rc=$?
[ $rc -eq 4 ] && ok "03:10 refuses in quiet hours" || bad "03:10: rc=$rc want 4"

run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=0310 AGENT_GATE_QUIET_OK=1; rc=$?
[ $rc -eq 0 ] && ok "AGENT_GATE_QUIET_OK=1 overrides quiet hours" || bad "quiet override: rc=$rc want 0"

run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=0310 AGENT_GATE_QUIET_OK=1 HERMES_SUPERVISED_CHILD=1; rc=$?
[ $rc -eq 4 ] && ok "quiet override does not clear the agent marker" || bad "override+marker: rc=$rc want 4"

run AGENT_GATE_TEST=1 AGENT_GATE_QUIET_OK=1 AGENT_GATE_NOW_HHMM=1200; rc=$?
[ $rc -eq 4 ] && ok "quiet override does not clear a missing TTY" || bad "override+no TTY: rc=$rc want 4"

# Edges of the window: 02:29 and 05:30 are outside, 02:30 and 05:29 inside.
for t in 0229 0530; do
  run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=$t; rc=$?
  [ $rc -eq 0 ] && ok "$t is outside quiet hours" || bad "$t: rc=$rc want 0"
done
for t in 0230 0529; do
  run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=$t; rc=$?
  [ $rc -eq 4 ] && ok "$t is inside quiet hours" || bad "$t: rc=$rc want 4"
done

# The seams are inert without AGENT_GATE_TEST=1.
run AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200; rc=$?
[ $rc -eq 4 ] && ok "FORCE_TTY is ignored without AGENT_GATE_TEST=1" || bad "seam leak: rc=$rc want 4"

# Refusal text.
run
if grep -q '^STOP\. This is a power/deploy action and agents may not run it\. Ask the operator to run: task infra:wol:eisen$' "$work/err"; then
  ok "refusal carries STOP and the exact human command"
else
  bad "refusal text: $(cat "$work/err")"
fi
[ ! -s "$work/out" ] && ok "refusal writes nothing to stdout" || bad "refusal wrote to stdout"

# Sourced form: agent_gate_is_agent reports without exiting.
out="$(env -u HERMES_SUPERVISED_CHILD bash -c '. "$1"; agent_gate_is_agent && echo agent || echo person' _ "$gate" </dev/null)"
[ "$out" = agent ] && ok "sourced agent_gate_is_agent says agent without a TTY" || bad "sourced: got '$out'"
out="$(AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 env -u HERMES_SUPERVISED_CHILD bash -c '. "$1"; agent_gate_is_agent && echo agent || echo person' _ "$gate" </dev/null)"
[ "$out" = person ] && ok "sourced agent_gate_is_agent says person with a forced TTY" || bad "sourced forced: got '$out'"

exit $fail
