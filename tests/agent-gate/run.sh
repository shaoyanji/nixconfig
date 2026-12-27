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

# Wiring: every task in flake/policies.nix gatedTasks has a cmd line that runs the
# gate with its own name. Same shape the policy matches: a `- bash ...` line or a
# case-arm `*) bash ...` line, never summary prose. The list is read from the
# policy so the two cannot drift.
gate_cmd_in_block() { # <taskfile> <task>
  awk -v key="  $2:" -v call="bash scripts/task/lib/agent-gate.sh $2 " '
    $0 == key { inb = 1; next }
    inb && /^  [^ #]/ { exit }
    inb { t = $0; sub(/^[ \t]+/, "", t)
          if (index(t, "- " call) == 1 || index(t, "*) " call) == 1) found = 1 }
    END { exit found ? 0 : 1 }' "$1"
}
tasks="$(sed -n 's/^ *{file = "\([^"]*\)"; task = "\([^"]*\)";}.*/\1 \2/p' "$repo/flake/policies.nix")"
[ "$(printf '%s\n' "$tasks" | grep -c .)" -ge 10 ] && ok "policy lists $(printf '%s\n' "$tasks" | grep -c .) gated tasks" || bad "could not read gatedTasks from flake/policies.nix"
while read -r f t; do
  [ -n "$f" ] || continue
  if gate_cmd_in_block "$repo/$f" "$t"; then ok "$t runs the gate as a cmd"; else bad "$t has no gate cmd line in $f"; fi
done <<< "$tasks"

# Matcher self-check: prose naming the gate must not pass, a cmd line must.
printf 'tasks:\n  a:b:\n    summary: >\n      uses scripts/task/lib/agent-gate.sh a:b somewhere\n    cmds:\n      - echo hi\n  c:d:\n    cmds:\n      - bash scripts/task/lib/agent-gate.sh a:b "x"\n' | sed '1d' >"$work/tf.yml"
gate_cmd_in_block "$work/tf.yml" "a:b" && bad "matcher accepted summary prose" || ok "matcher rejects summary prose"
printf '  a:b:\n    cmds:\n      - bash scripts/task/lib/agent-gate.sh a:b "x"\n' >"$work/tf.yml"
gate_cmd_in_block "$work/tf.yml" "a:b" && ok "matcher accepts a cmd line" || bad "matcher rejected a cmd line"

# dev:qmd:sync:eisen skips the gate for read-only flags. That skip is safe only
# while the script handles each of them before any WoL or power action.
dev="$repo/taskfiles/dev.yml"
for fl in --dry-run --check --status --help -h; do
  grep -qF -- "*\" $fl \"*" "$dev" && ok "dev.yml skips the gate for $fl" || bad "dev.yml case lacks $fl"
done
qs="$repo/scripts/task/qmd-eisen-embed-sync.sh"
for fl in '--check)' '--status)' '--dry-run)' '-h|--help)'; do
  grep -qF -- "    $fl" "$qs" && ok "qmd-eisen-embed-sync parses $fl" || bad "qmd-eisen-embed-sync no longer parses $fl"
done
main_body="$(awk '/^main\(\) \{/,/^}/' "$qs")"
printf '%s\n' "$main_body" | awk '/CHECK_ONLY/{c=NR} /STATUS_ONLY/{s=NR} /run_sync/{r=NR} END{exit (c && s && r && c<r && s<r) ? 0 : 1}' \
  && ok "--check and --status return from main before run_sync (the only WoL path)" || bad "main no longer handles --check/--status before run_sync"
grep -q 'if \[\[ "\$DRY_RUN" -eq 1 \]\]' "$qs" && ok "--dry-run is guarded before the WoL send" || bad "--dry-run guard missing"

exit $fail
