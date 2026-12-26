#!/usr/bin/env bash
# Regression fixture for scripts/task/pane-watch.sh — the pane state report the
# pane-idle-watch cron reads to decide what to drive.
#
# What it pins, because each is a mistake on record or one keystroke away:
#   * a state comes from the composer text or a working/thinking/tool line that
#     advances across two samples, never from a timer's magnitude. Footer chrome
#     is not a state either: (`SWE-2 High · bypass · 1 shell ↓  ctrl+o to expand edits`)
#     and Devin's static Braille header sit on every screen, busy or idle;
#   * an `ssh` pane is included and classified, never blanket-skipped: a
#     capture showing an agent TUI is IDLE/BUSY (a pane attached to delphi's
#     freebuff over the tunnel stays driveable), a raw remote shell is SKIP and
#     never typed into, and SKIP is an ssh-only verdict — a local shell pane
#     with no TUI marker is UNKNOWN;
#   * `TMUX_TMPDIR` is exported by the script itself: a cron job inherits none,
#     and without it every pane reads UNKNOWN while the server is alive;
#   * a missing server is one `UNKNOWN: no tmux server` line at exit 0 — not a
#     crash, and not one UNKNOWN per window that never existed.
#
# tmux is stubbed on PATH, so the fixture proves classification without a live
# session and cannot disturb a pane.
#
# Coverage is asserted both ways: a case listed below that stops running, or one
# that runs without being listed, fails the fixture.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/pane-watch.sh"
[ -f "$script" ] || { echo "fixture: $script missing" >&2; exit 2; }

expected="an idle composer reads IDLE
a released session reads RELEASED, not IDLE
a freebuff free-session-ended composer reads RELEASED, not IDLE
a numbered selection prompt reads MODAL, not UNKNOWN
a devin permission footer reads MODAL, not IDLE
a two-part question modal reads MODAL, not UNKNOWN
an agy first-run splash reads IDLE, not MODAL
a freebuff referral popup reads MODAL, not IDLE
a freebuff referral popup above the composer reads MODAL, not IDLE
a freebuff project-directory picker reads MODAL, not UNKNOWN
a commit summary quoting modal chrome stays IDLE
a released session on an ssh pane reads RELEASED, not SKIP
a freepi onboarding prompt reads MODAL, not SKIP
a Secret Shield setup prompt reads MODAL, not UNKNOWN
a long-answer free-pi pane reads IDLE, not UNKNOWN
an advancing working timer reads BUSY
an advancing thinking spinner reads BUSY
an advancing free-pi Working row reads BUSY
an agy background task bar reads BUSY
an agy running footer reads BUSY
an idle agy footer without the cancel hint reads IDLE
a devin Goal running footer reads BUSY
a transcript quoting the goal footer stays IDLE
a live freebuff coarse timer reads BUSY
a stale typing timer beside a live composer reads IDLE
a capture with no marker reads UNKNOWN
no window list is one UNKNOWN line at exit 0
a blank target row is skipped
an ssh pane showing an agent TUI reads IDLE
an ssh pane showing a working timer reads BUSY
an ssh pane at a raw remote shell reads SKIP
an ssh pane with a dead TUI above its shell prompt reads SKIP
a local pane with a dead TUI above its shell prompt reads UNKNOWN
a dot-only ssh tunnel capture reads the remote agent as IDLE
a dot-only ssh tunnel uses the pane command host and session
a blank ssh tunnel capture reads the remote agent as BUSY through the roster
a blank ssh tunnel uses the roster host and session
a blank wrapper pane with an ssh child uses the remote capture
a blank ssh tunnel capture at a plain remote shell reads SKIP
a local shell pane is UNKNOWN, not SKIP
the persistent footer chrome is not BUSY
a transcript quoting the running chrome is not BUSY
a tail line quoting the running chrome is not BUSY
a full-width composer box does not hide the working line
the Braille header logo is not BUSY
several panes report in window order
TMUX_TMPDIR defaults to the server socket dir
an exported TMUX_TMPDIR is preserved
a dead declared pane writes a redacted death receipt and posts blocked
a declared lane at a bare shell writes a death receipt and posts blocked
a released declared pane sends Enter once and records backoff
a released pane inside backoff is not healed again
a released lane after max heal retries escalates to Hermes
a modal declared pane escalates to Hermes"

fail=0
cases=0
ran=()
ok() { echo "ok   $*"; }
bad() {
  echo "FAIL $*"
  fail=1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
log="$work/tmux-calls"
out=""
rc=0

# The stub records every call with the TMUX_TMPDIR it saw, so both the
# classification and the exported socket dir are observable. It answers
# list-windows with the scenario's target rows and capture-pane with the
# scenario's capture file for that pane.
cat >"$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
printf 'TMUX_TMPDIR=%s %s\n' "${TMUX_TMPDIR:-unset}" "$*" >>"${TMUX_STUB_LOG:?}"
case "${1:-}" in
  list-windows) printf '%s\n' "${TMUX_STUB_TARGETS:-}" ;;
  capture-pane)
    target=""
    while [ $# -gt 0 ]; do
      case "$1" in -t) target="$2"; shift 2 ;; *) shift ;; esac
    done
    count_file="$TMUX_STUB_CAPTURES/$target.count"
    n=0
    [ -f "$count_file" ] && n=$(cat "$count_file")
    n=$((n + 1))
    printf '%s' "$n" >"$count_file"
    if [ -f "${TMUX_STUB_CAPTURES:?}/$target.$n" ]; then
      cat "$TMUX_STUB_CAPTURES/$target.$n"
    elif [ -f "${TMUX_STUB_CAPTURES:?}/$target" ]; then
      cat "$TMUX_STUB_CAPTURES/$target"
    fi
    ;;
esac
exit 0
STUB
chmod +x "$work/bin/tmux"
cat >"$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$work/bin/sleep"
cat >"$work/bin/ps" <<'STUB'
#!/usr/bin/env bash
cat "${TMUX_STUB_PS:-/dev/null}"
STUB
chmod +x "$work/bin/ps"
cat >"$work/bin/nix" <<'STUB'
#!/usr/bin/env bash
cat "${TMUX_STUB_ROSTER:-/dev/null}"
STUB
chmod +x "$work/bin/nix"
cat >"$work/bin/xs-stub" <<'STUB'
#!/usr/bin/env bash
printf 'SUBJECT=%s|ACTION=%s|OUTCOME=%s|RATIONALE=%s\n' "${SUBJECT:-}" "${ACTION:-}" "${OUTCOME:-}" "${RATIONALE:-}" >>"${PANE_XS_LOG:?}"
STUB
chmod +x "$work/bin/xs-stub"
cat >"$work/bin/ssh" <<'STUB'
#!/usr/bin/env bash
printf 'ssh %s\n' "$*" >>"${TMUX_STUB_LOG:?}"
capture="${TMUX_STUB_SSH_CAPTURE:?}"
count_file="$capture.count"
n=0
[ -f "$count_file" ] && n=$(cat "$count_file")
n=$((n + 1))
printf '%s' "$n" >"$count_file"
if [ -f "$capture.$n" ]; then
  cat "$capture.$n"
elif [ -f "$capture" ]; then
  cat "$capture"
else
  exit 255
fi
STUB
chmod +x "$work/bin/ssh"

scenario() { # name
  mkdir -p "$work/$1/captures"
  : >"$work/$1/targets"
  : >"$work/$1/ps"
  : >"$work/$1/roster.json"
  : >"$work/$1/ssh-capture"
  : >"$work/$1/xs-calls"
}
target() { printf '%s\n' "$2" >>"$work/$1/targets"; }
pane() { printf '%s\n' "$3" >"$work/$1/captures/$2"; }

watch() { # scenario [env...]
  local name="$1"
  shift
  : >"$log"
  rm -f "$work/$name/captures"/*.count "$work/$name/ssh-capture.count"
  out="$(
    env "$@" PATH="$work/bin:$PATH" TMUX_STUB_LOG="$log" \
      TMUX_STUB_CAPTURES="$work/$name/captures" \
      TMUX_STUB_TARGETS="$(cat "$work/$name/targets")" \
      TMUX_STUB_PS="$work/$name/ps" \
      TMUX_STUB_ROSTER="$work/$name/roster.json" \
      TMUX_STUB_SSH_CAPTURE="$work/$name/ssh-capture" \
      PANE_DEATHS_DIR="$work/$name/deaths" \
      PANE_BACKOFF_STATE="$work/$name/backoff.json" \
      PANE_WATCH_XS_POST="$work/bin/xs-stub" \
      PANE_XS_LOG="$work/$name/xs-calls" \
      bash "$script" 2>"$work/$name/err"
  )"
  rc=$?
}

check() { # label scenario expected-output
  cases=$((cases + 1))
  ran+=("$1")
  if [ "$rc" != 0 ]; then
    bad "$1: exit $rc, want 0 — $(cat "$work/$2/err")"
    return
  fi
  if [ "$out" != "$3" ]; then
    bad "$1: got '$(tr '\n' '|' <<<"$out")' want '$(tr '\n' '|' <<<"$3")'"
    return
  fi
  ok "$1"
}

check_log() { # label needle
  cases=$((cases + 1))
  ran+=("$1")
  if grep -q -- "$2" "$log"; then ok "$1"; else bad "$1: $(cat "$log")"; fi
}

record_case() { # label
  cases=$((cases + 1))
  ran+=("$1")
}

# --- the three states ---------------------------------------------------------
scenario idle
target idle 'agents:2.0|bash'
pane idle 'agents:2.0' '  Add to the current task'
watch idle
check "an idle composer reads IDLE" idle 'IDLE: agents:2.0'

# A released freebuff session (agents:1.1, 2026-12-05 23:25 → 2026-12-06 03:38)
# keeps its header, model footer and hints but drops a model picker where the
# composer sat. UNKNOWN hid it for 193 minutes; IDLE would invite a nudge that
# cannot start a turn.
scenario released
target released 'agents:1.0|bash'
pane released 'agents:1.0' '  One limitation worth stating:  checks:quick  proves repo hygiene, not the new behavior.
                                                                                              ⎘ • 5m 16s • △▽
┌───────────────────────────────────────────────────────────────────────────────────────────────┐
│ This session was released. Choose a model to start a new session.                                             │
│ Enter: retry  Esc: back to draft                                                                              │
└───────────────────────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · ~/Documents/nixconfig · /model to change · Chat: do a system sweep
 ← for history · ? for help'
watch released
check "a released session reads RELEASED, not IDLE" released 'RELEASED: agents:1.0'

# freebuff's other stop shape: the free allotment is spent, so the composer is
# still drawn and still accepts text, but sending one starts a brand-new session
# (agents:1.1, 2026-12-08 00:04). IDLE there is a nudge that silently opens a new
# session on a metered model — the operator's choice, never a steward's.
scenario ended
target ended 'agents:1.1|bash'
pane ended 'agents:1.1' '  ╭────────────────────────────────────────────────────────────────────────╮
  │ Error                                                                  │
  │ Your free session ended, so the agent stopped here. Send a message to  │
  │ start a new session and continue.                                      │
  ╰────────────────────────────────────────────────────────────────────────╯
╭──────────────────────────────────────────────────────────────────────────────╮
│  ▍Enter a coding task or / for commands                                      │
╰──────────────────────────────────────────────────────────────────────────────╯
 DeepSeek V4.1 Flash Fast • high · ~/Documents/nixconfig · /model to change ·
 Chat: do a system sweep and read the emails...
 ← for history · ? for help'
watch ended
check "a freebuff free-session-ended composer reads RELEASED, not IDLE" ended 'RELEASED: agents:1.1'

# devin parks a turn on a numbered question (agents:4.1, 2026-12-07 05:45: the
# private-input choice for PR 38). `❭` marks the caret's option and
# `↑↓ select · ↵ confirm` is the footer, so the composer is gone: Enter confirms
# whatever is highlighted. UNKNOWN left the choice to a steward's diligence,
# and a nudge's paste+Enter would have picked "Make repo public".
scenario modal
target modal 'agents:4.0|bash'
pane modal 'agents:4.0' '── Private input ────────────────────────────────────────────────────────────────

  ❭ 1 Make repo public
    2 Fix GH_PAT scope
    3 Remove private input
      Other
─────────────────────────────────────────────────────────────────────────────────
↑↓ select · ↵ confirm · ? help me out · esc cancel'
watch modal
check "a numbered selection prompt reads MODAL, not UNKNOWN" modal 'MODAL: agents:4.0'

# Devin's tool-permission selector (agents:2.1, 2026-12-24 16:48: the
# Exec(git fetch) prompt above a composer). Its footer is
# `↑↓ select · ←→ 1-4 scope · e edit · ↵ confirm · esc cancel`, which the old
# `↑↓ select · ↵ confirm` pattern did not match, so a parked lane read IDLE and
# a nudge would have been typed into a question. The marker is the footer, not
# the option list, so this fixture carries the footer and not the options.
scenario perm-modal
target perm-modal 'agents:6.0|bash'
pane perm-modal 'agents:6.0' '❭ Allow       ← ◼◼◼◼ → Once     Exec(git fetch)
  Bypass mode
  Deny

↑↓ select · ←→ 1-4 scope · e edit · ↵ confirm · esc cancel'
watch perm-modal
check "a devin permission footer reads MODAL, not IDLE" perm-modal 'MODAL: agents:6.0'

# A freebuff/devin ask_user parks on a two-part question with a Submit button.
# The header and first question sit above the 12-line capture trim, so this
# fixture proves the footer marker (`↑↓ navigate • Enter select`), not a header
# match (2026-12-20 0:1.1: pane-watch read UNKNOWN on a live parked modal and
# a nudge's Enter would have confirmed the caret).
scenario ask-modal
target ask-modal 'agents:1.1|bash'
pane ask-modal 'agents:1.1' '  I can'"'"'t find the proposal list you mean in the repo or the ledger.
  I need one clarification before I start:
  • Thinking
╭────────────────────────────────────────────────────────────────────────────────── Some questions for you ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╮
│  1. What should the "AGENTS.nix migration" do? The note corpus is already on xs (commit 0c8c6a9c) and AGENTS.nix is now 101 lines of ontology only.
│    ○ Finish and thin AGENTS.nix now
│    ○ Move ontology out, then delete/shrink AGENTS.nix
│    ○ Convert AGENTS.nix to another format
│    ○ Custom
│
│▶ 2. Which proposed projects should I do?
│  ↳ (click to answer)
│
│╭──────────╮
││  Submit  │    ↑↓ navigate • Enter select
│╰──────────╯
╰────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╯
 DeepSeek V4.1 Flash Fast • Balanced · ~/Documents/nixconfig · /model to change · Chat: ZeroClaw Package Source Verification
 ← for history · ? for help'
watch ask-modal
check "a two-part question modal reads MODAL, not UNKNOWN" ask-modal 'MODAL: agents:1.1'

# agents:3.1, 2026-12-26: the first-run splash ("Introducing Gemini Helium …
# esc to dismiss") is an onboarding banner, not a question — esc is its
# documented dismiss and the footer is ordinary agent chrome. It reads IDLE;
# the steward dismisses it with esc and nudges the lane, it does not park it.
scenario agy-splash-modal
target agy-splash-modal 'agents:3.1|bash'
pane agy-splash-modal 'agents:3.1' '  Introducing Gemini Helium
  esc to dismiss
> 
? for shortcuts                auto · Gemini Helium · low'
watch agy-splash-modal
check "an agy first-run splash reads IDLE, not MODAL" agy-splash-modal 'IDLE: agents:3.1'

scenario referral-popup-modal
target referral-popup-modal 'agents:6.1|bash'
pane referral-popup-modal 'agents:6.1' ' ┌──────────────────────────────────────────────────────────────────┐
 │ 11 day streak                                                    │
 │ May use data for AI training                                     │
 │                                                                  │
 │ ✦ Refer friends → earn hours:                                    │
 │                                                                  │
 │ ⎘ Copy invite link  Learn More ↵                                 │
 └──────────────────────────────────────────────────────────────────┘
│  ▍Enter a coding task or / for commands                                      │'
watch referral-popup-modal
check "a freebuff referral popup reads MODAL, not IDLE" referral-popup-modal 'MODAL: agents:6.1'

scenario referral-popup-separated-modal
target referral-popup-separated-modal 'agents:6.1|bash'
pane referral-popup-separated-modal 'agents:6.1' ' ┌──────────────────────────────────────────────────────────────────┐
 │ 11 day streak                                                    │
 │ May use data for AI training                                     │
 │                                                                  │
 │ ✦ Refer friends → earn hours:                                    │
 │                                                                  │
 │ ⎘ Copy invite link  Learn More ↵                                 │
 └──────────────────────────────────────────────────────────────────┘

╭──────────────────────────────────────────────────────────────────────────────╮
│                                                                              │
│  ▍Enter a coding task or / for commands                                      │
│                                                                              │
╰──────────────────────────────────────────────────────────────────────────────╯
 DeepSeek V4.1 Flash Fast • Balanced · /tmp/fleetmcp · /model to change · Chat:
 New chat
 ← for history · ? for help'
watch referral-popup-separated-modal
check "a freebuff referral popup above the composer reads MODAL, not IDLE" referral-popup-separated-modal 'MODAL: agents:6.1'

# agents:6.1, 2026-12-26: freebuff's project-directory picker parks on a boxed
# recent list — `Recent:`, numbered `[N] path` rows and an `Open` button — with
# none of the select/confirm chrome modal_re reads, and its
# `▍Select project directory...` prompt scrolls off the 12-line window. The
# `│  Open  │` button is the box-anchored marker the tail still holds.
scenario filepicker-modal
target filepicker-modal 'agents:6.1|bash'
pane filepicker-modal 'agents:6.1' '                           │ 📁   mcp-hub                                             │
                           │ 📁   pics                                                │
                           │ 📁   Pictures                                            │
                           │ 📁   vaults                                              │
                           │ 📁   vps-status                                          │
                           └──────────────────────────────────────────────────────────┘
                           Recent:
                            [1] ~/Documents/nixconfig
─────────────────────────────────────────────────────────────────────────────────────────────────────────────────
                                                                             ┌────────┐
                           ~                                                 │  Open  │
                                                                             └────────┘'
watch filepicker-modal
check "a freebuff project-directory picker reads MODAL, not UNKNOWN" filepicker-modal 'MODAL: agents:6.1'

# agents:3.1, 2026-12-26: its own e58f3773 commit summary scrolled through the
# capture quoting the modal strings that commit had just added (`esc to
# dismiss`, `Refer friends → earn hours`, `Copy invite link`) while the agy
# composer sat empty — the whole-capture modal grep read MODAL and the lane
# escalated to Hermes while idle. The question chrome lives at the bottom of
# the screen; a scrollback quote above the composer is history.
scenario scrollback-modal-quote
target scrollback-modal-quote 'agents:3.1|bash'
pane scrollback-modal-quote 'agents:3.1' '  splash and freebuff referral popup as MODAL); git push is finishing in the background.
  ☲ [ground] — Committed and pushed e58f3773 (5d19a0af..e58f3773 main -> main): added esc to dismiss and
  Refer friends → earn hours|Copy invite link to modal_re in scripts/task/pane-watch.sh:105 plus agy-splash-
  modal and referral-popup-modal in tests/pane-watch/run.sh:332-352.
  ☱ [validate] — task checks:pane-watch:test passed (exit 0, pane-watch fixture: 52 cases, including both new
  cases).
  ☰ [synthesize] — Both agents:3.1 first-run splash and agents:6.1 referral popup now classify as MODAL
  instead of IDLE.
─────────────────────────────────────────────────────────────────────────────────────────────────────────────────
>
─────────────────────────────────────────────────────────────────────────────────────────────────────────────────
? for shortcuts                                                                        auto · Gemini Helium · low'
watch scrollback-modal-quote
check "a commit summary quoting modal chrome stays IDLE" scrollback-modal-quote 'IDLE: agents:3.1'

scenario working
target working 'agents:2.0|bash'
pane working 'agents:2.0' '⠋ working... 12s  ■ Esc'
pane working 'agents:2.0.2' '⠋ working... 13s  ■ Esc'
watch working
check "an advancing working timer reads BUSY" working 'BUSY: agents:2.0'

scenario thinking
target thinking 'agents:2.0|bash'
pane thinking 'agents:2.0' '⠋ Thinking · 8s (esc twice to interrupt)'
pane thinking 'agents:2.0.2' '⠋ Thinking · 9s (esc twice to interrupt)'
watch thinking
check "an advancing thinking spinner reads BUSY" thinking 'BUSY: agents:2.0'

scenario free-pi-working
target free-pi-working 'agents:3.0|bash'
pane free-pi-working 'agents:3.0' '── ⠧ Working · 54s ──
  Type to steer while it works'
pane free-pi-working 'agents:3.0.2' '── ⠧ Working · 55s ──
  Type to steer while it works'
watch free-pi-working
check "an advancing free-pi Working row reads BUSY" free-pi-working 'BUSY: agents:3.0'

# agy keeps a free composer while a background task runs: the only busy signal is
# the task row (`● [HH:MM:SS] … running`) and `N task(s) · /tasks` in the footer,
# both static across two samples. Read as IDLE, a steward typed into a working lane.
scenario agy-task
target agy-task 'agents:5.0|bash'
pane agy-task 'agents:5.0' 'Running task checks:quick to gate docs/storage-hygiene.md.

────────────────────────────────────────────────────────────────────────────────
>

────────────────────────────────────────────────────────────────────────────────
  ● [05:05:00] task checks:quick running
────────────────────────────────────────────────────────────────────────────────
                             auto · Gemini 4 Hydrogen · low · 1 task(s) · /tasks'
pane agy-task 'agents:5.0.2' 'Running task checks:quick to gate docs/storage-hygiene.md.

────────────────────────────────────────────────────────────────────────────────
>

────────────────────────────────────────────────────────────────────────────────
  ● [05:05:00] task checks:quick running
────────────────────────────────────────────────────────────────────────────────
                             auto · Gemini 4 Hydrogen · low · 1 task(s) · /tasks'
watch agy-task
check "an agy background task bar reads BUSY
a live freebuff coarse timer reads BUSY" agy-task 'BUSY: agents:5.0'

# agy's other running shape: a footer `esc to cancel` beside the model line over
# an ordinary `>` composer, with no timer and no task bar. Static across two
# samples, so busy_re's advancing-line path ends UNKNOWN and idle_re's `^>` read
# it IDLE while the pane was running greps and a gate (agents:3.1, 2026-12-16
# 03:25 on delphi, the appflow prep-row turn) — a steward's nudge went into a
# lane already mid-turn. The idle footer carries the model line alone.
scenario agy-running
target agy-running 'agents:3.0|agy'
pane agy-running 'agents:3.0' '● Ran (task checks:appflow) failed (ctrl+o to expand)

  Located link() and sync() in modules/plugins/appflow/sync.py; waiting for task checks:appflow baseline to finish.

○ Thought for 3.6s (Fallback logic for empty applications scans message text for phrases)
● Explored 1 file (sync.py)
⣟  Initial check of application synchronization logic reveals a gap when applications are empty, missing phrase matches entirely
└ Tip: Use /feedback to share your experience with the team.
────────────────────────────────────────────────────────────────────────────────
>

────────────────────────────────────────────────────────────────────────────────
esc to cancel                                                              auto · Gemini 4 Hydrogen · low'
watch agy-running
check "an agy running footer reads BUSY" agy-running 'BUSY: agents:3.0'

scenario agy-idle
target agy-idle 'agents:3.0|agy'
pane agy-idle 'agents:3.0' '  • Gate: task checks:host HOST=frieren passed (2350 assertions, rc=0).
  • Ledger: posted done to xs on nixconfig:nixos-upgrade-dbus-reload-1216.

────────────────────────────────────────────────────────────────────────────────
>

────────────────────────────────────────────────────────────────────────────────
                                                                           auto · Gemini 4 Hydrogen · low'
watch agy-idle
check "an idle agy footer without the cancel hint reads IDLE" agy-idle 'IDLE: agents:3.0'

# devin's goal footer (agents:2.1, 2026-12-13 20:55): a composer that keeps drawing
# `❭ continue` rows plus a `✱ Continuing goal (turn 11)` line that never moves between
# samples made the advancing-line rule call a lane mid-application IDLE while its own
# footer said `● Goal running`. The footer state is written only while the goal runs
# (paused/complete/cleared/blocked/marked are the other devin states), so the marker
# requires the footer's `· ●` pair: a transcript QUOTING it mid-sentence is not a
# state, same rule as the running chrome above.
scenario devin-goal
target devin-goal 'agents:2.1|bash'
pane devin-goal 'agents:2.1' '  ✓ timeout 90 scripts/task/nix-tool.sh run agent-browser open (+3 lines)

  ● ~/Documents/nixconfig
────────────────────────── Pull origin merge for Gemini protocol o… ─
❭ continue
  continue
  continue


────────────────────────────────────────────────────────────
SWE-2.1 Medium · bypass · ● Goal running                                       ctrl+o to expand edits'
watch devin-goal
check "a devin Goal running footer reads BUSY" devin-goal 'BUSY: agents:2.1'

scenario devin-goal-quote
target devin-goal-quote 'agents:2.1|bash'
pane devin-goal-quote 'agents:2.1' '  • Pane 2 (0:2.1, devin local): IDLE in pane-watch.sh but footer shows ● Goal running (left untouched)
  • Pane 1 (0:1.1, freebuff local): IDLE

● Ran 3 commands (+2 lines)

────────────────────────────────────────────────────────────
>
────────────────────────────────────────────────────────────
? for shortcuts                                             auto · Gemini 4 Hydrogen · low'
watch devin-goal-quote
check "a transcript quoting the goal footer stays IDLE" devin-goal-quote 'IDLE: agents:2.1'

scenario freebuff-coarse-timer
target freebuff-coarse-timer 'agents:1.0|freebuff'
pane freebuff-coarse-timer 'agents:1.0' 'working...  1h 3m  ■ Esc
Add to the current task (/ for commands)'
pane freebuff-coarse-timer 'agents:1.0.2' 'working...  1h 3m  ■ Esc
Add to the current task (/ for commands)'
watch freebuff-coarse-timer
check "a live freebuff coarse timer reads BUSY" freebuff-coarse-timer 'BUSY: agents:1.0'

scenario stale-typing
target stale-typing 'agents:4.0|bash'
pane stale-typing 'agents:4.0' 'compacted output above
⠋ Typing · 12s
❭'
pane stale-typing 'agents:4.0.2' 'compacted output above
⠋ Typing · 12s
❭'
watch stale-typing
check "a stale typing timer beside a live composer reads IDLE" stale-typing 'IDLE: agents:4.0'

scenario unknown
target unknown 'agents:2.0|bash'
pane unknown 'agents:2.0' 'some log line and then nothing at all'
watch unknown
check "a capture with no marker reads UNKNOWN" unknown 'UNKNOWN: agents:2.0'

# --- no server: one line, exit 0 ---------------------------------------------
scenario noserver
watch noserver
check "no window list is one UNKNOWN line at exit 0" noserver 'UNKNOWN: no tmux server or no agent panes'

# --- a blank row is not a pane ------------------------------------------------
scenario blank
target blank ''
target blank 'agents:2.0|bash'
pane blank 'agents:2.0' 'Enter a coding task or / for commands'
watch blank
check "a blank target row is skipped" blank 'IDLE: agents:2.0'

# --- ssh panes: the tunnel is driveable, a raw shell is not --------------------
scenario ssh-idle
target ssh-idle 'agents:3.0|ssh'
pane ssh-idle 'agents:3.0' '  Enter a coding task or / for commands'
watch ssh-idle
check "an ssh pane showing an agent TUI reads IDLE" ssh-idle 'IDLE: agents:3.0'

# The same released picker seen through an ssh pane is a live agent TUI, not a
# raw remote shell: SKIP would be the wrong answer, RELEASED is the right one.
scenario ssh-released
target ssh-released 'agents:3.0|ssh'
pane ssh-released 'agents:3.0' '│ This session was released. Choose a model to start a new session. │
│ Enter: retry  Esc: back to draft                                   │
 DeepSeek V4.1 Flash Fast • high · ~/Documents/nixconfig
 ← for history · ? for help'
watch ssh-released
check "a released session on an ssh pane reads RELEASED, not SKIP" ssh-released 'RELEASED: agents:3.0'

# free-pi v0.6.35 draws its product header instead of the old `free-pi - dev`
# footer, and its first-run drive prompt is a parked yes/no. The capture is kept
# long on purpose: capture_pane trims to the last 12 non-empty lines, so the
# header is gone by the time the ssh gate runs and only the footer lane
# (`🔥 Particle-1 · free`) plus the `↑↓ navigate enter select` modal footer are
# left to prove this is an agent TUI and not a raw remote shell.
scenario freepi-modal
target freepi-modal 'agents:5.1|ssh'
pane freepi-modal 'agents:5.1' ' ›π Freepi v0.6.35 · 🔥 Particle-1 · Free Unlimited: limited time
What'"'"'s new in Freepi 0.6.35:
  • Freepi now asks before a message spends credits you bought or were given.
  • After a model switch, Freepi tells you when the first message sends the whole conversation again.
  • The "Payment received" line shows the right number of credits after a purchase.
That code has expired or has been fully claimed.
──────────────────────────────────────────────────────────
 New: a private cloud drive for your agent
 Your agent gets an encrypted cloud drive to keep its work: 5 GB, free. Files are encrypted on this computer and private to you. No one at Freepi can open them. Ask your
 agent any time to get a file back.
 Set it up now? You can also type /drive later, or let your agent set it up when it needs it (it will ask you first).
 → Yes
   No
 ↑↓ navigate  enter select  escape/ctrl+c cancel
──────────────────────────────────────────────────────────
🔥 Particle-1 · free  ~   4,000 + 3,000 credits'
watch freepi-modal
check "a freepi onboarding prompt reads MODAL, not SKIP" freepi-modal 'MODAL: agents:5.1'

# agents:5.1, 2026-12-26: free-pi's Secret Shield setup panel is a parked
# question (`Enter / Y Enable Secret Shield (recommended) [N] Skip`) that the
# old modal_re did not match, so the pane read UNKNOWN and a nudge's Enter would
# have answered the operator. The capture is the real remote screen, with the
# Particle-1 footer and the tmux status line so the ssh gate sees an agent TUI.
scenario secret-shield-modal
target secret-shield-modal 'agents:5.1|ssh'
pane secret-shield-modal 'agents:5.1' '╭─ ● Secret Shield · local privacy ───────────╮
│  Keep credentials off the wire automatically (best-effort):      │
│  ✓ API keys & tokens (OpenAI, Anthropic, Stripe, GitHub, JWT)   │
│  ✓ Private keys (PEM / SSH / TLS key blocks)                     │
│  ✓ Crypto secrets (WIF, xprv, EVM keys, Solana, seed phrases)   │
│  Replaced with local placeholders before leaving your machine    │
│  and restored transparently in replies and tool calls.           │
│  Vault stays on this device (~/.free-pi/agent) · /secret-shield  │
╰──────────────────────────────────────────────────────────────────╯
   Enter / Y  Enable Secret Shield (recommended)    [N] Skip

🔥 Particle-1 · free  ~   4,000 + 3,000 credits
[redeem] 0:npm*                             "vera-elven-goddess" 03:52 26-Dec-26'
watch secret-shield-modal
check "a Secret Shield setup prompt reads MODAL, not UNKNOWN" secret-shield-modal 'MODAL: agents:5.1'

# A long-answer free-pi capture pushes the header above the 12-line window and
# shows only the answer tail, the composer dividers, and the credits footer
# (agents:5.1, 2026-12-25: read UNKNOWN before credits left · resets was matched).
scenario freepi-long-answer
target freepi-long-answer 'agents:5.1|ssh'
pane freepi-long-answer 'agents:5.1' '  line 1 of a long free-pi answer
  line 2 of a long free-pi answer
  line 3 of a long free-pi answer
  line 4 of a long free-pi answer
  line 5 of a long free-pi answer
  line 6 of a long free-pi answer
  line 7 of a long free-pi answer
  line 8 of a long free-pi answer
  line 9 of a long free-pi answer
────────────────────────────────────────────────────────────────────
────────────────────────────────────────────────────────────────────
🔥 DeepSeek V4.1 Flash · free  ~                  4,000 + 3,000 credits left · resets 12:00 AM
[redeem] 0:npm*                                                "Freepi - dev" 16:44 25-Dec-26'
watch freepi-long-answer
check "a long-answer free-pi pane reads IDLE, not UNKNOWN" freepi-long-answer 'IDLE: agents:5.1'

scenario ssh-busy
target ssh-busy 'agents:3.0|ssh'
pane ssh-busy 'agents:3.0' '❭ deploy the gate
⠋ Running tools · 31s'
pane ssh-busy 'agents:3.0.2' '❭ deploy the gate
⠋ Running tools · 32s'
watch ssh-busy
check "an ssh pane showing a working timer reads BUSY" ssh-busy 'BUSY: agents:3.0'

scenario ssh-shell
target ssh-shell 'agents:3.0|ssh'
pane ssh-shell 'agents:3.0' 'devji@delphi:~$ tmux ls
agents: 3 windows (created Mon Nov 24 09:11:04 2026)'
watch ssh-shell
check "an ssh pane at a raw remote shell reads SKIP" ssh-shell 'SKIP: agents:3.0 (remote shell, not driven)'

# A dead TUI's scrollback is not a composer: its `❭ /exit` and `devin -r` hints
# sit above the bash prompt the pane dropped back to (agents:2.1 on 2026-12-06,
# after the orchestrator exited devin and ran its session-db vacuum). The tmux
# status line an attached ssh pane ends on is chrome, not the last content row.
scenario ssh-dead-tui-shell
target ssh-dead-tui-shell 'agents:2.1|ssh'
pane ssh-dead-tui-shell 'agents:2.1' ' Both ledger rows are posted under nixconfig:redaction-remediation-1205.
❭ /exit
 devin -r pointed-verbena
 resumes this session · devin -r lists recent sessions
devji@lumi:~/Documents/nixconfig$ python3 -c "import sqlite3; db.close()" && echo VACUUM_DONE
VACUUM_DONE
devji@lumi:~/Documents/nixconfig$
[lumi-agen0:bash*                                                                          "lumi" 18:37 05-Dec-26'
watch ssh-dead-tui-shell
check "an ssh pane with a dead TUI above its shell prompt reads SKIP" ssh-dead-tui-shell 'SKIP: agents:2.1 (remote shell, not driven)'

scenario ssh-dots-remote-idle
target ssh-dots-remote-idle 'agents:2.1|ssh|100'
pane ssh-dots-remote-idle 'agents:2.1' '................................................................'
cat >"$work/ssh-dots-remote-idle/ps" <<'EOF'
100 1 nu -nu
101 100 /usr/bin/ssh -t devji@lumi tmux new-session -A -s lumi-agen0 devin -c
EOF
printf '%s\n' '  Add to the current task' >"$work/ssh-dots-remote-idle/ssh-capture"
watch ssh-dots-remote-idle
check "a dot-only ssh tunnel capture reads the remote agent as IDLE" ssh-dots-remote-idle 'IDLE: agents:2.1'
check_log "a dot-only ssh tunnel uses the pane command host and session" 'ssh .*devji@lumi.*tmux capture-pane -t lumi-agen0'

scenario ssh-blank-remote-busy
target ssh-blank-remote-busy 'agents:2.1|ssh|200'
pane ssh-blank-remote-busy 'agents:2.1' ''
cat >"$work/ssh-blank-remote-busy/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":2,"session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
printf '%s\n' '❭ deploy the gate' '⠋ Running tools · 31s' >"$work/ssh-blank-remote-busy/ssh-capture.1"
printf '%s\n' '❭ deploy the gate' '⠋ Running tools · 32s' >"$work/ssh-blank-remote-busy/ssh-capture.2"
watch ssh-blank-remote-busy
check "a blank ssh tunnel capture reads the remote agent as BUSY through the roster" ssh-blank-remote-busy 'BUSY: agents:2.1'
check_log "a blank ssh tunnel uses the roster host and session" 'ssh .*devji@100\.110\.93\.14.*tmux capture-pane -t lumi-agen0'

scenario ssh-wrapper-blank-remote-idle
target ssh-wrapper-blank-remote-idle 'agents:2.1|nu|300'
pane ssh-wrapper-blank-remote-idle 'agents:2.1' ''
cat >"$work/ssh-wrapper-blank-remote-idle/ps" <<'EOF'
300 1 nu -nu
301 300 /run/current-system/sw/bin/ssh -p 10033 devji@93.127.139.146
EOF
cat >"$work/ssh-wrapper-blank-remote-idle/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":2,"session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
printf '%s\n' '  Enter a coding task or / for commands' >"$work/ssh-wrapper-blank-remote-idle/ssh-capture"
watch ssh-wrapper-blank-remote-idle
check "a blank wrapper pane with an ssh child uses the remote capture" ssh-wrapper-blank-remote-idle 'IDLE: agents:2.1'

scenario ssh-blank-remote-shell
target ssh-blank-remote-shell 'agents:2.1|ssh|400'
pane ssh-blank-remote-shell 'agents:2.1' ''
cat >"$work/ssh-blank-remote-shell/ps" <<'EOF'
400 1 nu -nu
401 400 /usr/bin/ssh -t devji@lumi tmux new-session -A -s lumi-agen0 devin -c
EOF
printf '%s\n' 'devji@lumi:~$ ' >"$work/ssh-blank-remote-shell/ssh-capture"
watch ssh-blank-remote-shell
check "a blank ssh tunnel capture at a plain remote shell reads SKIP" ssh-blank-remote-shell 'SKIP: agents:2.1 (remote shell, not driven)'

scenario local-shell
target local-shell 'agents:1.0|bash'
pane local-shell 'agents:1.0' 'devji@frieren:~/Documents/nixconfig$ git status -sb
## main...origin/main'
watch local-shell
check "a local shell pane is UNKNOWN, not SKIP" local-shell 'UNKNOWN: agents:1.0'

# Same scrollback trap on a local window: devin was started in the window and
# exited, so its `❭ /exit` row is history and the shell prompt below it is the
# truth. UNKNOWN keeps the steward's hands off without claiming SKIP (ssh-only).
scenario local-dead-tui-shell
target local-dead-tui-shell 'agents:1.0|bash'
pane local-dead-tui-shell 'agents:1.0' '❭ /exit
 resumes this session · devin -r lists recent sessions
devji@delphi:~/Documents/nixconfig$'
watch local-dead-tui-shell
check "a local pane with a dead TUI above its shell prompt reads UNKNOWN" local-dead-tui-shell 'UNKNOWN: agents:1.0'

# --- chrome is not a state ----------------------------------------------------
scenario footer
target footer 'agents:1.0|bash'
pane footer 'agents:1.0' '  Add to the current task
SWE-2 High · bypass · 1 shell ↓  ctrl+o to expand edits'
watch footer
check "the persistent footer chrome is not BUSY" footer 'IDLE: agents:1.0'

# agents:5.1, 2026-12-09: the transcript itself discussed the chrome — the running_re
# strings sat in scrollback text while the composer below was live, and a whole-capture
# grep read the pane BUSY for as long as the quote stayed in the window. The chrome is
# a footer shape: only a match on a tail line is the state.
scenario quoted-chrome
target quoted-chrome 'agents:5.1|bash'
pane quoted-chrome 'agents:5.1' 'the regex matches ■ Esc anywhere in the capture
and Type to steer while it works is quoted here too
esc twice to interrupt appears in this discussion
more transcript output lines follow below
further output line of the agent transcript
another transcript line scrolling downward
yet more transcript text here
still more of the transcript body
closing transcript line before the composer
  Add to the current task'
watch quoted-chrome
check "a transcript quoting the running chrome is not BUSY" quoted-chrome 'IDLE: agents:5.1'

# The tail window is not enough on its own: a lane that quotes the strings in its
# last three lines (a grep, a diff of this script) is still a discussion. Only the
# chrome shape is the state — a timer word on the line and the marker ending it —
# so the same tail read IDLE whether or not the quote reaches it.
scenario quoted-chrome-tail
target quoted-chrome-tail 'agents:5.1|bash'
pane quoted-chrome-tail 'agents:5.1' 'earlier output from the lane
the watcher greps for ■ Esc and for esc twice to interrupt
and Type to steer while it works shows up in this sentence
  Add to the current task'
watch quoted-chrome-tail
check "a tail line quoting the running chrome is not BUSY" quoted-chrome-tail 'IDLE: agents:5.1'

# The box rows are full-width spaces: grep -v '^$' keeps them, so eleven of them
# push the working line out of the 12-line window and a working pane read IDLE.
scenario boxchrome
target boxchrome 'agents:1.0|bash'
pane boxchrome 'agents:1.0' "$(printf '⠋ working... 12s  ■ Esc\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n  ▍Add to the current task (/ for commands)' \
  "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" \
  "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" \
  "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')")"
pane boxchrome 'agents:1.0.2' "$(printf '⠋ working... 14s  ■ Esc\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n  ▍Add to the current task (/ for commands)' \
  "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" \
  "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')" \
  "$(printf '%120s' '')" "$(printf '%120s' '')" "$(printf '%120s' '')")"
watch boxchrome
check "a full-width composer box does not hide the working line" boxchrome 'BUSY: agents:1.0'

scenario logo
target logo 'agents:1.0|bash'
pane logo 'agents:1.0' '⣿⣿⣿⣿ ⠿⢿
  Add to the current task'
watch logo
check "the Braille header logo is not BUSY" logo 'IDLE: agents:1.0'

# --- several panes, window order ---------------------------------------------
scenario multi
target multi 'agents:1.0|bash'
target multi 'agents:2.0|bash'
pane multi 'agents:1.0' '  Add to the current task'
pane multi 'agents:2.0' '⠋ working... 3s  ■ Esc'
pane multi 'agents:2.0.2' '⠋ working... 4s  ■ Esc'
watch multi
check "several panes report in window order" multi 'IDLE: agents:1.0
BUSY: agents:2.0'

# --- TMUX_TMPDIR is exported by the script, not inherited ---------------------
scenario tmpdir
target tmpdir 'agents:2.0|bash'
pane tmpdir 'agents:2.0' '  Add to the current task'
watch tmpdir -u TMUX_TMPDIR
check "TMUX_TMPDIR defaults to the server socket dir" tmpdir 'IDLE: agents:2.0'
check_log "TMUX_TMPDIR defaults to the server socket dir" 'TMUX_TMPDIR=/run/user/1000 '

watch tmpdir TMUX_TMPDIR=/run/user/4242
check "an exported TMUX_TMPDIR is preserved" tmpdir 'IDLE: agents:2.0'
check_log "an exported TMUX_TMPDIR is preserved" 'TMUX_TMPDIR=/run/user/4242 '

# --- crash forensics and bounded RELEASED refresh -----------------------------
scenario dead-declared
target dead-declared 'agents:2.0|bash|100|1'
pane dead-declared 'agents:2.0' 'fatal error sk-projFixtur3fixtur3fixtur3fix last words'
cat >"$work/dead-declared/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":2,"name":"devin-local","session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
watch dead-declared
check "a dead declared pane writes a redacted death receipt and posts blocked" dead-declared 'DEAD: agents:2.0'
receipt=$(find "$work/dead-declared/deaths" -name 'devin-local-*.log' 2>/dev/null | head -1)
if [ -n "$receipt" ] && grep -qF '[REDACTED]' "$receipt" && ! grep -qF 'sk-proj' "$receipt"; then
  ok "the death receipt exists and is redacted"
else
  bad "death receipt missing or unredacted: ${receipt:-none}"
fi
if grep -q "capture-pane -p -S -100 -t agents:2.0" "$log"; then
  ok "the receipt captures the last 100 lines"
else
  bad "no 100-line capture: $(cat "$log")"
fi
if grep -qF 'SUBJECT=nixconfig:pane-devin-local' "$work/dead-declared/xs-calls" &&
  grep -qF 'OUTCOME=blocked: devin-local DEAD' "$work/dead-declared/xs-calls" &&
  grep -qF "deaths/devin-local-" "$work/dead-declared/xs-calls"; then
  ok "the dead lane posts a blocked xs frame with the receipt path"
else
  bad "xs frame missing: $(cat "$work/dead-declared/xs-calls")"
fi

scenario bare-shell-declared
target bare-shell-declared 'agents:2.0|bash'
pane bare-shell-declared 'agents:2.0' '❭ /exit
devji@delphi:~/Documents/nixconfig$'
cat >"$work/bare-shell-declared/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":2,"name":"devin-local","session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
watch bare-shell-declared
check "a declared lane at a bare shell writes a death receipt and posts blocked" bare-shell-declared 'DEAD: agents:2.0'
receipt=$(find "$work/bare-shell-declared/deaths" -name 'devin-local-*.log' 2>/dev/null | head -1)
if [ -n "$receipt" ] && grep -qF 'OUTCOME=blocked: devin-local SHELL' "$work/bare-shell-declared/xs-calls"; then
  ok "the bare shell lane has a receipt and a SHELL blocked frame"
else
  bad "bare shell receipt/frame missing: ${receipt:-none} $(cat "$work/bare-shell-declared/xs-calls")"
fi
if grep -q 'send-keys' "$log"; then bad "a bare shell lane was typed into"; else ok "a bare shell lane is never typed into"; fi

scenario released-heal
target released-heal 'agents:2.0|bash'
pane released-heal 'agents:2.0' 'This session was released. Choose a model to start a new session.'
cat >"$work/released-heal/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":2,"name":"devin-local","session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
watch released-heal
check "a released declared pane sends Enter once and records backoff" released-heal 'RELEASED: agents:2.0'
if grep -q "send-keys -t agents:2.0 Enter" "$log"; then ok "the RELEASED refresh sends Enter"; else bad "no Enter sent: $(cat "$log")"; fi
if [ "$(jq -r '."agents:2".level' "$work/released-heal/backoff.json" 2>/dev/null)" = 1 ]; then
  ok "the heal records level 1 in backoff.json"
else
  bad "backoff level wrong: $(cat "$work/released-heal/backoff.json" 2>/dev/null)"
fi
receipt=$(find "$work/released-heal/deaths" -name 'devin-local-*.log' 2>/dev/null | head -1)
if [ -n "$receipt" ] && grep -qF 'OUTCOME=blocked: devin-local RELEASED' "$work/released-heal/xs-calls" &&
  ! grep -qF 'escalate to Hermes' "$work/released-heal/xs-calls"; then
  ok "the RELEASED hit writes a receipt and a non-escalating blocked frame"
else
  bad "RELEASED receipt/frame wrong: ${receipt:-none} $(cat "$work/released-heal/xs-calls")"
fi
watch released-heal
record_case "a released pane inside backoff is not healed again"
if [ "$out" = 'RELEASED: agents:2.0' ] && ! grep -q 'send-keys' "$log"; then
  ok "a released pane inside backoff is not healed again"
else
  bad "backoff did not suppress the second heal: out='$out' log=$(cat "$log")"
fi

scenario released-max
target released-max 'agents:2.0|bash'
pane released-max 'agents:2.0' 'This session was released. Choose a model to start a new session.'
cat >"$work/released-max/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":2,"name":"devin-local","session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
printf '%s\n' '{"agents:2":{"level":3,"last":0}}' >"$work/released-max/backoff.json"
watch released-max
check "a released lane after max heal retries escalates to Hermes" released-max 'RELEASED: agents:2.0'
if ! grep -q 'send-keys' "$log" && grep -qF 'escalate to Hermes' "$work/released-max/xs-calls"; then
  ok "an exhausted RELEASED lane escalates instead of typing"
else
  bad "max-retry escalation wrong: log=$(cat "$log") xs=$(cat "$work/released-max/xs-calls")"
fi

scenario modal-declared
target modal-declared 'agents:4.0|bash'
pane modal-declared 'agents:4.0' '  ❭ 1 Make repo public
↑↓ select · ↵ confirm'
cat >"$work/modal-declared/roster.json" <<'EOF'
{"session":"agents","windows":[{"window":4,"name":"lumi-devin","session":"lumi-agen0","ssh":"devji@100.110.93.14","port":0}]}
EOF
watch modal-declared
check "a modal declared pane escalates to Hermes" modal-declared 'MODAL: agents:4.0'
if ! grep -q 'send-keys' "$log" && grep -qF 'escalate to Hermes' "$work/modal-declared/xs-calls"; then
  ok "a MODAL lane escalates to Hermes and is never typed into"
else
  bad "modal escalation wrong: log=$(cat "$log") xs=$(cat "$work/modal-declared/xs-calls")"
fi

# --- coverage, both ways ------------------------------------------------------
while IFS= read -r name; do
  grep -qxF -- "$name" <<<"$expected" || bad "unlisted case: ${name}"
done < <(printf '%s\n' "${ran[@]}" | sort -u)
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF -- "$name" <<<"$(printf '%s\n' "${ran[@]}")" || bad "case never ran: $name"
done <<<"$expected"

echo "pane-watch fixture: ${cases} cases"
[ "$fail" = 0 ] || exit 1
