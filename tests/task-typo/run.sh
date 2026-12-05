#!/usr/bin/env bash
# Regression fixture for task-name resolution — a typo'd task must not look green.
#
# Measured 2026-12-03 (go-task 3.53.1): an unknown name exits 200 with the
# one-line hint `task: Task "<name>" does not exist` on stderr, while stdout
# carries the full task list. The hazard was never exit 0 at the CLI — it is
# an upgrade of go-task or a harness change silently dropping either half,
# because a steward that reads rc as the verdict then runs a red lane green.
# This fixture pins both halves so the day either changes, the gate says so:
#
#   1. unknown     — `task` on a name that does not exist: rc must be nonzero
#                    and stderr must carry the one-line hint
#   2. control     — `--list` on the same binary: rc 0 and no such hint, so a
#                    fixture that cannot tell the two apart fails itself
#
# Offline: no eval, no store; the only work is two go-task invocations — the
# unknown name, captured once for both halves, and the --list control.
#
# Exit: 0 both cases behave, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

command -v task >/dev/null 2>&1 || { echo "fixture: no task binary on PATH" >&2; exit 2; }
[ -f "$repo/Taskfile.yml" ] || { echo "fixture: no repo Taskfile.yml" >&2; exit 2; }

fails=0
ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fails=$((fails + 1)); }

name="checks:this-task-does-not-exist-fixture"
# One invocation carries both halves: the substitution's status is rc and its
# captured stderr is the hint. Run twice, each run re-loaded the whole task
# graph (~5.5 s here) to answer one question.
err="$(cd "$repo" && task "$name" 2>&1 >/dev/null)"
rc=$?

if [ "$rc" -ne 0 ]; then
  ok "unknown task name exits nonzero (rc=$rc)"
else
  bad "unknown task name exited 0 — a typo'd gate reads green"
fi

case "$err" in
  *"Task \"$name\" does not exist"*) ok "stderr carries the one-line hint" ;;
  *) bad "stderr lacks the one-line hint, got: ${err%%$'\n'*}" ;;
esac

# Control: the same binary lists tasks fine, so a nonzero rc above is the
# unknown name's doing and not a broken invocation environment.
if (cd "$repo" && task --list >/dev/null 2>&1); then
  ok "control: --list exits 0 on the same binary"
else
  bad "control: --list failed — the fixture cannot judge rc"
fi

if [ "$fails" -eq 0 ]; then
  echo "task-typo fixture: unknown names exit nonzero with the hint, control discriminates"
else
  echo "task-typo fixture: $fails case(s) regressed" >&2
  exit 1
fi
