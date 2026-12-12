#!/usr/bin/env bash
# system-audit-check.sh — prove the ~/SYSTEM.md audit machinery is working.
#
# The nightly audit is itself an unattended system, and each of its parts has
# failed silently at least once:
#   schedule — the user timer is what starts it at all (05:00, Persistent).
#   outcome  — /var/lib/agy-system/last-run is the sentinel's input; `fallback`
#              means every agent tier failed and SYSTEM.md was left untouched.
#   runner   — the deployed script can lag the repo until a rebuild.
#   triage   — measured 2026-12-12: `systemone-decision` prints a human banner
#              before its JSON, so piping the whole stream into `toon -e` wrote
#              a 0-byte TOON and the audit reported "0 TIER 1 items" as if it
#              had decided anything at all.
#
# Exit 0 = all legs pass, 1 = a failure (the failing leg is named).

set -uo pipefail

SYSTEM_FILE="${SYSTEM_FILE:-/home/devji/SYSTEM.md}"
STATE_FILE="${AGY_STATE_FILE:-/var/lib/agy-system/last-run}"
UNIT="agy-nightly-system"
MAX_AGE_HOURS="${MAX_AGE_HOURS:-30}"

FAILS=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; FAILS=$((FAILS + 1)); }

# --- 1. the audited document ------------------------------------------------
if [ -s "$SYSTEM_FILE" ] && grep -q '^## Scorecard' "$SYSTEM_FILE"; then
  pass "SYSTEM.md present with a Scorecard ($(wc -c < "$SYSTEM_FILE") bytes)"
else
  fail "SYSTEM.md missing, empty, or has no '## Scorecard' section: $SYSTEM_FILE"
fi

# --- 2. the schedule that runs it ------------------------------------------
timer_state=$(systemctl --user is-active "$UNIT.timer" 2>/dev/null || true)
next=$(systemctl --user show "$UNIT.timer" -p NextElapseUSecRealtime --value 2>/dev/null || true)
if [ "$timer_state" = "active" ] && [ -n "$next" ] && [ "$next" != "0" ]; then
  pass "$UNIT.timer active, next elapse $next"
else
  fail "$UNIT.timer is '${timer_state:-unknown}' with next elapse '${next:-<none>}'"
fi

# --- 3. the last outcome it recorded ---------------------------------------
if [ -r "$STATE_FILE" ]; then
  IFS=$'\t' read -r ts outcome reason < "$STATE_FILE" || true
  age_s=$(( $(date +%s) - $(date -d "$ts" +%s 2>/dev/null || echo 0) ))
  if [ "$outcome" = "fallback" ]; then
    fail "last audit fell back to no agent: $ts — $reason"
  elif [ "$age_s" -gt $((MAX_AGE_HOURS * 3600)) ]; then
    fail "last audit outcome is stale: $ts (${age_s}s old, limit ${MAX_AGE_HOURS}h)"
  else
    pass "last audit outcome '$outcome' at $ts (${age_s}s old)"
  fi
else
  fail "no outcome record at $STATE_FILE (the audit has never completed here)"
fi

# --- 4. the deployed runner carries the banner fix -------------------------
runner=$(systemctl --user show "$UNIT.service" -p ExecStart --value 2>/dev/null \
  | grep -o '/nix/store/[^ ;"]*agy-system-runner' | head -1)
if [ -n "$runner" ] && [ -r "$runner" ]; then
  if grep -Fq "sed -n '/^{/,\$p'" "$runner"; then
    pass "deployed runner strips the triage banner ($runner)"
  else
    fail "deployed runner predates the banner fix — the pre-triage writes an empty TOON until a rebuild ($runner)"
  fi
else
  fail "cannot locate the deployed runner script from $UNIT.service ExecStart"
fi

# --- 5. the pre-triage actually decides ------------------------------------
if command -v systemone-decision >/dev/null 2>&1; then
  raw=$(mktemp)
  enc=$(mktemp)
  trap 'rm -f "$raw" "$enc"' EXIT
  if systemone-decision --model julia-1 triage-system "$SYSTEM_FILE" 2>/dev/null \
       | sed -n '/^{/,$p' > "$raw" \
     && jq -e '.items' "$raw" >/dev/null 2>&1; then
    tier1=$(jq '[.. | objects | select(.protocol? == "TIER_1_IMMEDIATE_REPAIR")] | length' "$raw")
    if toon -e < "$raw" > "$enc" 2>/dev/null && [ -s "$enc" ] && toon -d < "$enc" >/dev/null 2>&1; then
      pass "triage decodes end-to-end: $tier1 TIER 1 immediate repair item(s), $(wc -c < "$enc") B TOON"
    else
      fail "triage JSON parsed but does not survive the toon -e / -d round trip"
    fi
  else
    fail "triage produced no parseable JSON (systemone-decision output shape changed?)"
  fi
else
  fail "systemone-decision is not on PATH"
fi

if [ "$FAILS" -gt 0 ]; then
  echo "system audit pipeline: $FAILS leg(s) failing" >&2
  exit 1
fi
echo "system audit pipeline: all legs pass"
