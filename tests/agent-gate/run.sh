#!/usr/bin/env bash
# Regression fixture for scripts/task/lib/agent-gate.sh, the refusal that keeps
# agents off power and deploy tasks (flake/policies.nix#side-effect-tasks-source-the-gate).
#
# What it pins:
#   * no TTY refuses (exit 4), because a gateway tool shell and cron have none;
#   * HERMES_SUPERVISED_CHILD and AGENT_SESSION (the pane marker) refuse even
#     when a TTY is forced;
#   * AGENT_GATE_UNIT exempts only a caller that names the same unit, and never
#     while either agent marker is set;
#   * the scripts the gated tasks call gate themselves, and qmd-eisen-embed-sync's
#     inlined copy of the check behaves like the lib;
#   * panes-rebuild and the headless wrappers export AGENT_SESSION;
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
    -u AGENT_GATE_NOW_HHMM -u AGENT_GATE_QUIET_OK -u AGENT_SESSION -u AGENT_GATE_UNIT "$@" \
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

# The pane marker: an agent pane has a pty, so only AGENT_SESSION tells it apart.
run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200 AGENT_SESSION=freebuff; rc=$?
[ $rc -eq 4 ] && ok "AGENT_SESSION refuses even with a TTY" || bad "AGENT_SESSION: rc=$rc want 4"
grep -q 'AGENT_SESSION is set' "$work/err" && ok "AGENT_SESSION refusal names the marker" || bad "refusal text lacks AGENT_SESSION: $(cat "$work/err")"
run AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=0310 AGENT_GATE_QUIET_OK=1 AGENT_SESSION=agy; rc=$?
[ $rc -eq 4 ] && ok "quiet override does not clear AGENT_SESSION" || bad "override+AGENT_SESSION: rc=$rc want 4"

# Unit exemption: a third argument names the unit that may skip the gate.
unit_run() { # <env assignments...>
  env -u HERMES_SUPERVISED_CHILD -u AGENT_GATE_TEST -u AGENT_GATE_FORCE_TTY \
    -u AGENT_GATE_NOW_HHMM -u AGENT_GATE_QUIET_OK -u AGENT_SESSION -u AGENT_GATE_UNIT "$@" \
    bash "$gate" qmd-eisen-embed-sync "$cmd" qmd-eisen-embed-sync </dev/null >"$work/out" 2>"$work/err"
}
unit_run AGENT_GATE_UNIT=qmd-eisen-embed-sync; rc=$?
[ $rc -eq 0 ] && ok "AGENT_GATE_UNIT alone exempts the named unit (no TTY, any hour)" || bad "unit exemption: rc=$rc want 0"
unit_run AGENT_GATE_UNIT=qmd-eisen-embed-sync AGENT_GATE_TEST=1 AGENT_GATE_NOW_HHMM=0310; rc=$?
[ $rc -eq 0 ] && ok "the unit exemption also covers quiet hours" || bad "unit at 03:10: rc=$rc want 0"
unit_run AGENT_GATE_UNIT=qmd-eisen-embed-sync AGENT_SESSION=freebuff; rc=$?
[ $rc -eq 4 ] && ok "AGENT_SESSION voids the unit exemption" || bad "unit+AGENT_SESSION: rc=$rc want 4"
unit_run AGENT_GATE_UNIT=qmd-eisen-embed-sync HERMES_SUPERVISED_CHILD=1; rc=$?
[ $rc -eq 4 ] && ok "HERMES_SUPERVISED_CHILD voids the unit exemption" || bad "unit+supervised: rc=$rc want 4"
unit_run AGENT_GATE_UNIT=something-else; rc=$?
[ $rc -eq 4 ] && ok "another unit name does not exempt" || bad "wrong unit: rc=$rc want 4"
run AGENT_GATE_UNIT=qmd-eisen-embed-sync; rc=$?
[ $rc -eq 4 ] && ok "a task-level gate (no unit argument) ignores AGENT_GATE_UNIT" || bad "task gate+unit: rc=$rc want 4"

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
tasks="$(awk '
  /gatedTasks = \[/ {inb = 1; next}
  inb && /^  \];/ {exit}
  inb {
    if (match($0, /file = "[^"]*"/)) f = substr($0, RSTART + 8, RLENGTH - 9)
    if (match($0, /task = "[^"]*"/)) t = substr($0, RSTART + 8, RLENGTH - 9)
    if (f != "" && t != "") {print f " " t; f = ""; t = ""}
  }' "$repo/flake/policies.nix")"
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

# --- Direct-script bypass: the scripts the gated tasks call gate themselves -----
# qmd-eisen-embed-sync.sh carries an inline copy of the check (the store build
# readFile()s it alone, so the lib path does not exist there). Extract it and run
# it through the same matrix as the lib so the two cannot drift.
inl="$work/inline.sh"
sed -n '/^# >>> agent-gate inline/,/^# <<< agent-gate inline/p' "$qs" >"$inl"
[ -s "$inl" ] && ok "qmd-eisen-embed-sync has the inline gate block" || bad "qmd inline gate block missing"
inrun() { # <env assignments...>
  env -u HERMES_SUPERVISED_CHILD -u AGENT_GATE_TEST -u AGENT_GATE_FORCE_TTY \
    -u AGENT_GATE_NOW_HHMM -u AGENT_GATE_QUIET_OK -u AGENT_SESSION -u AGENT_GATE_UNIT "$@" \
    bash -c '. "$1"; qmd_agent_gate' _ "$inl" </dev/null >"$work/out" 2>"$work/err"
}
inrun; rc=$?
[ $rc -eq 4 ] && ok "inline: no TTY refuses" || bad "inline no TTY: rc=$rc want 4"
inrun AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200; rc=$?
[ $rc -eq 0 ] && ok "inline: a person at 12:00 is allowed" || bad "inline person: rc=$rc want 0"
inrun AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200 HERMES_SUPERVISED_CHILD=1; rc=$?
[ $rc -eq 4 ] && ok "inline: HERMES_SUPERVISED_CHILD refuses" || bad "inline supervised: rc=$rc want 4"
inrun AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=1200 AGENT_SESSION=agy; rc=$?
[ $rc -eq 4 ] && ok "inline: AGENT_SESSION refuses" || bad "inline marker: rc=$rc want 4"
inrun AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=0310; rc=$?
[ $rc -eq 4 ] && ok "inline: quiet hours refuse" || bad "inline 03:10: rc=$rc want 4"
inrun AGENT_GATE_TEST=1 AGENT_GATE_FORCE_TTY=1 AGENT_GATE_NOW_HHMM=0310 AGENT_GATE_QUIET_OK=1; rc=$?
[ $rc -eq 0 ] && ok "inline: AGENT_GATE_QUIET_OK=1 overrides the clock" || bad "inline override: rc=$rc want 0"
inrun AGENT_GATE_UNIT=qmd-eisen-embed-sync; rc=$?
[ $rc -eq 0 ] && ok "inline: the unit marker alone passes (the systemd timer)" || bad "inline unit: rc=$rc want 0"
inrun AGENT_GATE_UNIT=qmd-eisen-embed-sync AGENT_SESSION=freebuff; rc=$?
[ $rc -eq 4 ] && ok "inline: AGENT_SESSION voids the unit marker" || bad "inline unit+marker: rc=$rc want 4"
inrun AGENT_GATE_UNIT=qmd-eisen-embed-sync HERMES_SUPERVISED_CHILD=1; rc=$?
[ $rc -eq 4 ] && ok "inline: HERMES_SUPERVISED_CHILD voids the unit marker" || bad "inline unit+supervised: rc=$rc want 4"
inrun; grep -q '^STOP\. This is a power/deploy action and agents may not run it\. Ask the operator to run: task dev:qmd:sync:eisen$' "$work/err" \
  && ok "inline: refusal names the human command" || bad "inline refusal text: $(cat "$work/err")"

# The real script, run directly with no TTY, refuses before any network call.
( cd "$repo" && env -u HERMES_SUPERVISED_CHILD -u AGENT_SESSION -u AGENT_GATE_UNIT -u AGENT_GATE_TEST \
    bash "$qs" </dev/null >"$work/out" 2>"$work/err" ); rc=$?
[ $rc -eq 4 ] && ok "qmd-eisen-embed-sync.sh run directly without a TTY refuses" || bad "direct qmd run: rc=$rc want 4"
grep -qF '"$CHECK_ONLY" -eq 0 && "$STATUS_ONLY" -eq 0 && "$DRY_RUN" -eq 0' "$qs" \
  && ok "qmd gate is skipped for --check, --status and --dry-run" || bad "qmd gate no longer skips the read-only flags"
# The gate runs after flag parsing (so --help and the read-only flags are open)
# and before main, the only caller of run_sync.
awk '/^qmd_agent_gate$/ || /^  qmd_agent_gate$/ {g=NR} /^main "\$@"/ {m=NR} END{exit (g && m && g<m) ? 0 : 1}' "$qs" \
  && ok "qmd gate call precedes main" || bad "qmd gate call missing or after main"

# The timer sets the unit marker, and the deny list carries the glob for it.
grep -qF 'environment.AGENT_GATE_UNIT = "qmd-eisen-embed-sync";' "$repo/hosts/frieren/infra-stack.nix" \
  && ok "frieren timer sets AGENT_GATE_UNIT" || bad "frieren timer lacks AGENT_GATE_UNIT"
grep -qF '"*AGENT_GATE_UNIT=*"' "$repo/modules/user/ai/hermes-persona/config.yaml" \
  && ok "hermes approvals.deny carries *AGENT_GATE_UNIT=*" || bad "approvals.deny lacks *AGENT_GATE_UNIT=*"

# deploy-netbook and instabox suspend self-gate; wake stays open for the cascade.
grep -q 'agent_gate infra:apply:host:netbook' "$repo/scripts/task/deploy-netbook.sh" \
  && ok "deploy-netbook.sh gates its apply path" || bad "deploy-netbook.sh lacks a self-gate"
grep -q 'agent_gate instabox:suspend' "$repo/scripts/task/instabox.sh" \
  && ok "instabox.sh gates suspend" || bad "instabox.sh suspend lacks a self-gate"
( cd "$repo" && env -u HERMES_SUPERVISED_CHILD -u AGENT_SESSION -u AGENT_GATE_UNIT -u AGENT_GATE_TEST \
    bash scripts/task/instabox.sh suspend nobody </dev/null >"$work/out" 2>"$work/err" ); rc=$?
[ $rc -eq 4 ] && ok "instabox.sh suspend without a TTY refuses" || bad "instabox suspend: rc=$rc want 4"
( cd "$repo" && env -u HERMES_SUPERVISED_CHILD -u AGENT_SESSION -u AGENT_GATE_UNIT -u AGENT_GATE_TEST \
    bash scripts/task/deploy-netbook.sh </dev/null >"$work/out" 2>"$work/err" ); rc=$?
[ $rc -eq 4 ] && ok "deploy-netbook.sh apply without a TTY refuses before any rsync" || bad "deploy-netbook: rc=$rc want 4"

# --- The marker is exported wherever an agent launches ---------------------------
pr="$repo/scripts/task/panes-rebuild.sh"
grep -q 'cmd="env AGENT_SESSION=\$lane \$cmd"' "$pr" && ok "panes-rebuild prefixes every roster command with env AGENT_SESSION=<lane>" || bad "panes-rebuild lost the env prefix"
grep -q "printf 'export AGENT_SESSION=%s" "$pr" && ok "panes-rebuild launcher scripts export AGENT_SESSION" || bad "launcher lacks export AGENT_SESSION"
grep -q 'tmux set-environment -t "=\$session" AGENT_SESSION' "$pr" && ok "panes-rebuild sets AGENT_SESSION at tmux session level" || bad "no session-level set-environment"
grep -q 'AGENT_SESSION=freebuff-headless' "$repo/modules/scripts/freebuff-headless.nix" && ok "freebuff-headless marks its tmux session" || bad "freebuff-headless lacks the marker"
grep -q 'AGENT_SESSION=freebuff-remote' "$repo/modules/user/ai/freebuff-remote.nix" && ok "freebuff-remote marks its interactive session" || bad "freebuff-remote lacks the marker"
grep -q 'AGENT_SESSION=agy-subagent' "$repo/modules/user/ai/antigravity-cli.nix" && ok "agy-subagent exports the marker" || bad "agy-subagent lacks the marker"

# Launcher behavior: run the real script's launcher-writing and prefix lines
# against a fake roster to prove the generated launcher exports the marker.
shim="$work/shim"; mkdir -p "$shim" "$work/state"
cat >"$shim/nix" <<'NIX'
#!/bin/sh
cat <<'JSON'
{"session":"agents","host":"__ME__","workdir":"/tmp","windows":[
 {"window":1,"name":"free buff","host":"__ME__","dir":"/tmp","command":"nu -c freebuff","target":"t","status":"local"}]}
JSON
NIX
sed -i "s|__ME__|fixturehost|g" "$shim/nix"
printf '#!/bin/sh\necho fixturehost\n' >"$shim/hostname"
cat >"$shim/tmux" <<'TMUX'
#!/bin/sh
echo "tmux $*" >>"$TMUX_LOG"
case "$1" in has-session) exit 1 ;; esac
exit 0
TMUX
for t in tmux nix hostname; do chmod +x "$shim/$t"; done
if command -v jq >/dev/null; then
  ( cd "$repo" && PATH="$shim:$PATH" TMUX_LOG="$work/tmux.log" XDG_STATE_HOME="$work/state" VERIFY_S=0 \
      bash "$pr" apply >"$work/pr.out" 2>&1 ); true
  l="$work/state/agent-panes/agents-1-free-buff.sh"
  if [ -f "$l" ]; then
    grep -q '^export AGENT_SESSION=free-buff$' "$l" && ok "generated launcher exports AGENT_SESSION=<lane>" || bad "launcher missing export: $(cat "$l")"
    grep -q '^exec env AGENT_SESSION=free-buff nu -c freebuff$' "$l" && ok "generated launcher command carries the env prefix" || bad "launcher exec line: $(grep '^exec' "$l")"
    grep -q 'tmux set-environment -t =agents AGENT_SESSION agents' "$work/tmux.log" && ok "apply sets tmux session environment" || bad "no set-environment in: $(cat "$work/tmux.log")"
  else
    bad "panes-rebuild apply wrote no launcher: $(tail -3 "$work/pr.out")"
  fi
else
  echo "skip launcher fixture: jq not on PATH"
fi

exit $fail
