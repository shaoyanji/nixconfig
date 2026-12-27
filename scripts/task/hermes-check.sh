#!/usr/bin/env bash
# checks:hermes — exercise the hermes surface without spending a token.
#
# Why the call-site section exists (2026-11-05): the agent cascade's Tier 3 ran
# `hermes -q "$prompt" --oneshot`. `-q` is an option of the `chat` subcommand,
# so argparse exited 2 before any model call — "'<prompt>' is not a `hermes`
# command" — and every job that reached Tier 3 fell through to Tier 4. That
# held for as long as the tier existed, and nothing noticed, because the only
# observer was an 03:00 job whose failure was a quiet WARN line. The check
# below reads the flags `hermes --help` publishes rather than a list kept here,
# so it keeps holding when the CLI changes.
#
# Everything is local and deterministic: no model call, no ssh, no writes.
# Exit 0 = clean, 1 = a defect.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/task/lib/hermes-paused.sh
. "$repo/scripts/task/lib/hermes-paused.sh"
fail=0

ok() { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*"; }
bad() {
  printf '  FAIL  %s\n' "$*" >&2
  fail=1
}
skip() { printf '  skip  %s\n' "$*"; }

# --- 1. call sites -----------------------------------------------------------
# A top-level invocation whose first argument is a flag must use a flag the
# top-level parser accepts. Subcommand invocations (`hermes chat …`) are left
# alone: an unknown subcommand fails loudly on its own.
echo "== call sites"
if ! command -v hermes >/dev/null 2>&1; then
  skip "hermes not on PATH — call sites not validated"
else
  # Published top-level flags: those in the `usage:` block plus those in the
  # top-level `options:` section (exactly two spaces of indent, so the
  # four-space subcommand list under `positional arguments:` is excluded).
  help_text="$(hermes --help 2>&1)"
  top_flags="$({
    printf '%s\n' "$help_text" | awk 'NR <= 8'
    printf '%s\n' "$help_text" | awk '/^options:/ { opts = 1; next } opts && /^  -/ { print }'
  } | grep -oE -- '-{1,2}[a-zA-Z][a-zA-Z-]*' | sort -u)"
  sites=0
  while IFS=: read -r where _line flag; do
    sites=$((sites + 1))
    if grep -qxF -- "$flag" <<<"$top_flags" ; then
      ok "$where: top-level $flag is published by hermes"
    else
      bad "$where: $flag is not a hermes top-level flag (it is likely a \`hermes chat\` option) — the tier exits 2 before running anything"
    fi
  done < <(
    # Comment lines are skipped on purpose: the cascade carries the broken
    # form in prose to explain why it is gone, and prose is not a call site.
    find "$repo/hosts" "$repo/scripts" "$repo/taskfiles" -type f \
      \( -name '*.nix' -o -name '*.sh' \) -print0 2>/dev/null |
      xargs -0 -r awk '
        {
          line = $0
          sub(/^[ \t]+/, "", line)
          if (line ~ /^#/) next
          if (!match($0, /hermes(_bin")? +-{1,2}[a-zA-Z][a-zA-Z-]*/)) next
          m = substr($0, RSTART, RLENGTH)
          n = split(m, parts, " ")
          print FILENAME ":" FNR ":" parts[n]
        }' | sed "s|^$repo/||"
  )
  [ "$sites" -gt 0 ] || warn "no top-level hermes call sites found — is the cascade still declared?"
fi

# --- 2. gateway -------------------------------------------------------------
echo "== gateway"
home="${HOME:-/home/devji}"
state="$home/.hermes/gateway_state.json"
if ! command -v systemctl >/dev/null 2>&1 || ! systemctl --user cat hermes-gateway >/dev/null 2>&1; then
  skip "no hermes-gateway user unit on this host"
elif ! systemctl --user is-active --quiet hermes-gateway; then
  bad "hermes-gateway is $(systemctl --user is-active hermes-gateway), not active"
else
  ok "hermes-gateway active"
  if command -v jq >/dev/null 2>&1 && [ -r "$state" ]; then
    # needs_attention is the daemon's own sticky signal: it survives a platform
    # reconnecting, so it is the honest health bit. A transient ConnectError
    # warning in the journal is not.
    attention="$(jq -r '(.platforms // {}) | to_entries[] | select(.value.needs_attention == true) | .key' "$state" 2>/dev/null)"
    [ -z "$attention" ] || bad "platform(s) flagged needs_attention: $(echo "$attention" | tr '\n' ' ')"
    jq -r '(.platforms // {}) | to_entries[] | "  ok    platform \(.key): \(.value.state)"' "$state" 2>/dev/null
    state_age=$(( $(date +%s) - $(stat -c %Y "$state") ))
    [ "$state_age" -lt 900 ] ||
      warn "gateway_state.json last written ${state_age}s ago — the daemon may be wedged"
  fi
  # The unit's PATH is what the daemon and every child it spawns resolve tools
  # from, and node/npm/npx and ffmpeg are dependencies of the gateway itself.
  # Neither is guaranteed by a profile after a switch: measured 2026-11-22,
  # ffmpeg survived only because a profile happened to carry it and node was
  # absent entirely, so `gateway.py`'s node probe and the audio/discord ffmpeg
  # calls would have failed. Assert the unit names both, and that they resolve
  # through that PATH, rather than trusting the module text.
  gateway_path="$(systemctl --user show hermes-gateway -p Environment 2>/dev/null |
    tr ' ' '\n' | sed -n 's/^Environment=PATH=//p; s/^PATH=//p' | head -1)"
  if [ -z "$gateway_path" ]; then
    warn "hermes-gateway unit exposes no Environment PATH — node/ffmpeg unasserted"
  else
    for want in nodejs ffmpeg; do
      case ":$gateway_path:" in
      *"$want"*) ok "hermes-gateway PATH names $want" ;;
      *) bad "hermes-gateway PATH has no $want — the unit lost the path modules/user/ai/hermes-user.nix adds" ;;
      esac
    done
    missing=""
    for bin in node ffmpeg; do
      env -i PATH="$gateway_path" bash -c "command -v $bin >/dev/null 2>&1" 2>/dev/null ||
        missing="$missing $bin"
    done
    if [ -z "$missing" ]; then
      ok "hermes-gateway PATH resolves node and ffmpeg"
    else
      bad "hermes-gateway PATH does not resolve:${missing}"
    fi
  fi
  # The unit file is not the running process: a unit switched but not restarted,
  # or a wrapper that rewrites PATH, leaves systemd's Environment and the
  # daemon's own environ disagreeing. /proc holds the environment the kernel
  # handed the daemon at exec, which is what every child it spawns inherits.
  main_pid="$(systemctl --user show -p MainPID --value hermes-gateway 2>/dev/null)"
  if [ -z "$main_pid" ] || [ "$main_pid" = "0" ] || [ ! -r "/proc/$main_pid/environ" ]; then
    warn "no readable /proc environ for hermes-gateway — live PATH unasserted"
  else
    live_path="$(tr '\0' '\n' <"/proc/$main_pid/environ" | sed -n 's/^PATH=//p' | head -1)"
    if [ -z "$live_path" ]; then
      warn "hermes-gateway process has no PATH in its environ"
    else
      for want in nodejs ffmpeg; do
        case ":$live_path:" in
        *"$want"*) ok "hermes-gateway process PATH names $want" ;;
        *) bad "hermes-gateway process PATH has no $want (unit and runtime disagree — restart the unit)" ;;
        esac
      done
      missing=""
      for bin in node ffmpeg; do
        env -i PATH="$live_path" bash -c "command -v $bin >/dev/null 2>&1" 2>/dev/null ||
          missing="$missing $bin"
      done
      if [ -z "$missing" ]; then
        ok "hermes-gateway process PATH resolves node and ffmpeg"
      else
        bad "hermes-gateway process PATH does not resolve:${missing}"
      fi
    fi
  fi
fi

# --- 3. cron -----------------------------------------------------------------
# A gateway that loses fire ownership books an unverified execution, and the next
# startup refuses to re-run it: the job is paused until a person resumes it
# (cron/scheduler_authority.py:145 raises, reconcile_pending pauses with
# "no automatic re-execution"). Measured 2026-11-22: pane-idle-watch sat paused
# 19:32 -> 19:43 after a restart, and no line anywhere failed — that job IS the
# pane steward, so a silent pause means idle panes are never driven. This is the
# gate for that, and for an incident left open.
#
# A third gate covers elapsed time. A cron run has no wall-clock ceiling: the
# watchdog in cron/scheduler.py trips only on 600 s of *idle*, so a run grinding
# through a depleted provider chain stays legal while holding the job's single
# slot (measured 2026-11-22: 4d97713f ran 839 s and the next ticks were skipped
# as "already running"). Terminal rows are history and are left alone; a live row
# is the scheduler's current state, and past 450 s it is a stuck cycle.
echo "== cron"
cron_store="$home/.hermes/cron"
if [ ! -r "$cron_store/jobs.json" ]; then
  skip "no $cron_store/jobs.json — nothing scheduled on this host"
elif ! command -v jq >/dev/null 2>&1; then
  skip "jq not on PATH — cron state unasserted"
else
  total="$(jq -r '(.jobs // []) | length' "$cron_store/jobs.json" 2>/dev/null)"
  # Intentional pauses are listed in the paused-ok file or HERMES_CHECK_PAUSED_OK
  # (scripts/task/lib/hermes-paused.sh); any other paused job still fails.
  paused_ok_file="${HERMES_CHECK_PAUSED_OK_FILE:-$home/.config/hermes/paused-ok}"
  classified="$(hermes_paused_classify "$cron_store/jobs.json" "$paused_ok_file")"
  paused="$(sed -n 's/^paused\t//p' <<<"$classified")"
  paused_allowed="$(sed -n 's/^ok\t//p' <<<"$classified")"
  case "$total" in
    '' | *[!0-9]*) warn "could not parse $cron_store/jobs.json" ;;
    *)
      [ -z "$paused_allowed" ] ||
        ok "paused on purpose (listed in $paused_ok_file or HERMES_CHECK_PAUSED_OK): $(echo "$paused_allowed" | tr '\n' ' ')"
      if [ -n "$paused" ]; then
        bad "paused job(s): $(echo "$paused" | tr '\n' ' ')— resume: hermes cron resume <id>; if the pause is intended, add the id to $paused_ok_file"
      elif [ -z "$paused_allowed" ]; then
        ok "no paused jobs ($total scheduled)"
      fi
      ;;
  esac
  if command -v sqlite3 >/dev/null 2>&1 && [ -r "$cron_store/executions.db" ]; then
    open="$(sqlite3 -cmd '.timeout 3000' "$cron_store/executions.db" \
      "select count(*) from cron_incidents where state in ('detected','alerted');" 2>/dev/null)"
    case "$open" in
      '' | *[!0-9]*) warn "could not read cron_incidents (db locked or schema moved)" ;;
      0) ok "no open cron incidents" ;;
      *) bad "$open open cron incident(s) — hermes cron incidents" ;;
    esac
    # 450 s is ~3x the median completed run (37-383 s across five cycles on
    # 2026-11-22), so a healthy cycle cannot reach it and a stuck one cannot hide
    # under it. julianday reads the +01:00 offset in claimed_at, so no localtime
    # term is needed or wanted here.
    if long_run="$(sqlite3 -cmd '.timeout 3000' "$cron_store/executions.db" \
      "select substr(id,1,8) || ' ' || cast((julianday('now') - julianday(claimed_at)) * 86400 as int) || 's' from executions where status = 'running' and (julianday('now') - julianday(claimed_at)) * 86400 > 450 order by claimed_at limit 3;" 2>/dev/null)"; then
      if [ -n "$long_run" ]; then
        bad "cron run(s) past 450s: $(echo "$long_run" | tr '\n' ' ')— the slot is held and ticks are skipped; hermes cron cancel <job id> frees it"
      else
        ok "no cron run older than 450s"
      fi
    else
      warn "could not read running executions (db locked or schema moved)"
    fi
  else
    skip "sqlite3 or $cron_store/executions.db unavailable — incidents unasserted"
  fi
fi

# --- 4. derived credential file --------------------------------------------
# ~/.hermes/.env is generated from the rendered file plus ~/.hermes/.env.local
# (hermes-env-sync). Values are never read, only drift: the question is whether
# a rotated sops key reached the file hermes actually loads.
echo "== secrets"
rendered=/run/secrets/rendered/hermes.env
dotenv="$home/.hermes/.env"
if [ ! -r "$rendered" ]; then
  skip "$rendered not readable (sops not rendered on this host)"
elif command -v hermes-env-sync >/dev/null 2>&1; then
  if drift="$(hermes-env-sync --check 2>&1)"; then
    local_keys=0
    if [ -f "$home/.hermes/.env.local" ]; then
      local_keys="$(wc -l <"$home/.hermes/.env.local" 2>/dev/null || echo 0)"
    fi
    ok "$dotenv matches $rendered (+ $local_keys local key(s))"
  else
    bad "credential file drifted: $drift"
  fi
elif [ ! -e "$dotenv" ]; then
  warn "no $dotenv and no hermes-env-sync on PATH yet — switch this host to install it"
else
  # Pre-switch fallback: compare key names only, report the same drift shape.
  keys() { grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$1" 2>/dev/null | tr -d '=' | sort -u; }
  only_rendered="$(comm -23 <(keys "$rendered") <(keys "$dotenv"))"
  if [ -n "$only_rendered" ]; then
    bad "rendered keys absent from $dotenv: $(echo "$only_rendered" | tr '\n' ' ')"
  else
    warn "hermes-env-sync is not installed yet; key names match but values are unverified"
  fi
fi

# --- 5. config version & persona -------------------------------------------
echo "== config"
persona="$repo/modules/user/ai/hermes-persona/config.yaml"
if grep -qE '^_config_version:' "$persona"; then
  ok "persona config.yaml is version-stamped ($(grep -m1 -oE '^_config_version: *[0-9]+' "$persona" | grep -oE '[0-9]+'))"
else
  bad "persona config.yaml has no _config_version — hermes reads it as v0 and reports drift on every doctor"
fi
# The gateway's own unit is denied to agent turns: on 2026-11-22 a Telegram turn
# ran `systemctl --user restart hermes-gateway` mid-answer, and every stop after
# that paid the 60 s shutdown watchdog because a 30 s cron drain plus teardown
# crossed the leash. The protection is YAML-only — nothing in the unit or the
# wrapper carries it — so it is asserted here, together with the shortened
# drain, or the next config edit silently hands the daemon back to its agents.
if ! command -v yq >/dev/null 2>&1; then
  skip "yq not on PATH — approvals.deny unasserted"
else
  # -r matters: without it every rule arrives JSON-quoted and no rule matches.
  deny="$(yq -p yaml -o json -r '.approvals.deny // [] | .[]' "$persona" 2>/dev/null)"
  missing=""
  for rule in \
    "systemctl --user restart hermes-gateway*" \
    "systemctl --user stop hermes-gateway*" \
    "systemctl --user kill hermes-gateway*" \
    "systemctl restart hermes-gateway*" \
    "systemctl stop hermes-gateway*" \
    "hermes gateway restart" \
    "hermes gateway stop" \
    "task infra:wol*" \
    "task -s infra:wol*" \
    "task infra:deploy*" \
    "task infra:apply*" \
    "task infra:rebuild*" \
    "task dev:qmd:sync:eisen*" \
    "task burgernas:wol*" \
    "task burgernas:poweroff*" \
    "task instabox:suspend*" \
    "task instabox:wake*" \
    "wakeonlan*" \
    "etherwake*" \
    "ether-wake*" \
    "bash scripts/task/qmd-eisen-embed-sync.sh*" \
    "systemctl start qmd-eisen-embed-sync*" \
    "nixos-rebuild*" \
    "ssh * poweroff*" \
    "ssh * shutdown*" \
    "ssh * reboot*" \
    "*AGENT_GATE_UNIT=*"; do
    grep -qxF -- "$rule" <<<"$deny" || missing="$missing|$rule"
  done
  if [ -z "$missing" ]; then
    ok "approvals.deny asserts the gateway self-unit, wake, deploy/apply/rebuild and AGENT_GATE_UNIT rules ($(grep -c . <<<"$deny") rules)"
  else
    bad "approvals.deny lost gateway self-unit, wake, deploy/apply/rebuild or AGENT_GATE_UNIT rule(s): $(tr '|' ' ' <<<"$missing" | sed 's/^ *//')"
  fi
  # command_allowlist: the shell-wrapper entries were removed so that
  # `bash -c 'task infra:wol:eisen'` is not pre-approved. Assert the file keeps
  # exactly the two legacy entries kept pending live `hermes approvals test`
  # verification (runbook: allowlist decision table). An entry PRE-APPROVES its
  # pattern, so an extra one is a widening.
  allow="$(yq -p yaml -o json -r '.command_allowlist // [] | .[]' "$persona" 2>/dev/null)"
  allow_want="delete in root path
execute_code"
  if [ "$(sort <<<"$allow")" = "$(sort <<<"$allow_want")" ]; then
    ok "command_allowlist holds only the two legacy entries and no shell-wrapper or upload pattern"
  else
    bad "command_allowlist differs from the documented two entries (a -c/-lc, heredoc or upload pattern is back?): $(tr '\n' '|' <<<"$allow")"
  fi
  # `// empty` is jq syntax and yq v4 errors on it, which read as "absent".
  drain="$(yq -p yaml -o json -r '.agent.cron_drain_timeout // ""' "$persona" 2>/dev/null)"
  case "$drain" in
    '' | *[!0-9]*)
      bad "agent.cron_drain_timeout is absent or not a number (${drain:-none}) — a stop waits the 30 s default and can cross the 60 s shutdown watchdog"
      ;;
    *)
      if [ "$drain" -le 10 ]; then
        ok "agent.cron_drain_timeout=$drain stays under the shutdown watchdog"
      else
        bad "agent.cron_drain_timeout=$drain is above 10 s — a stop can cross the watchdog again"
      fi
      ;;
  esac
fi
if command -v hermes >/dev/null 2>&1; then
  # Exit 3 is the deny verdict; the text is what names the reason.
  verdict="$(hermes approvals test 'systemctl --user restart hermes-gateway' 2>&1 || true)"
  if grep -q 'user-deny' <<<"$verdict" ; then
    ok "live verdict: the self-unit restart is denied to agent turns"
  else
    bad "live verdict does not deny \`systemctl --user restart hermes-gateway\`: $(grep -m1 'verdict' <<<"$verdict" || echo 'no verdict line')"
  fi
  # The wake and deploy paths are denied to agent turns the same way (operator-only,
  # see docs/hermes-autonomy-runbook.md). Only `user-deny` is a verified verdict
  # string (the check above relied on it before); everything else below is
  # classified from text and marked where that is a guess.
  for cmd in 'task infra:wol:eisen' 'task infra:apply:fleet' 'nixos-rebuild switch --flake .#frieren'; do
    verdict="$(hermes approvals test "$cmd" 2>&1 || true)"
    if grep -q 'user-deny' <<<"$verdict" ; then
      ok "live verdict: \`$cmd\` is denied to agent turns"
    else
      bad "live verdict does not deny \`$cmd\`: $(grep -m1 'verdict' <<<"$verdict" || echo 'no verdict line')"
    fi
  done
  # Shell-wrapped forms evade the prefix globs. With the four wrapper entries
  # gone from command_allowlist they must not be pre-approved. Whether the
  # verdict text for "no rule matched" says "not allowed", "ask" or something
  # else is NOT verified: user-deny is fine, text that reads as an allowlist or
  # allow verdict fails, anything else is reported as a warning to read.
  # wrapped_check LABEL COMMAND
  wrapped_check() {
    local label="$1" cmd="$2" v line
    v="$(hermes approvals test "$cmd" 2>&1 || true)"
    line="$(grep -m1 -i 'verdict' <<<"$v" || true)"
    if grep -q 'user-deny' <<<"$v" ; then
      ok "live verdict: $label is denied"
    elif [ -z "$line" ]; then
      warn "live verdict: $label printed no verdict line, read it: $(head -c 160 <<<"$v")"
    elif grep -qiE 'not[ -]?allow|not[ -]?approv|\bask\b|prompt|require|needs? approval' <<<"$line" ; then
      ok "live verdict: $label is not pre-approved (${line:-no verdict line})"
    elif grep -qiE 'allowlist|allow|approved|auto' <<<"$line" ; then
      bad "live verdict: $label looks pre-approved ($line) — a command_allowlist entry is live; sync the config (docs/hermes-autonomy-runbook.md)"
    else
      warn "live verdict: $label has an unrecognized verdict, read it: ${line:-$(head -c 160 <<<"$v")}"
    fi
  }
  wrapped_check "bash -c wake task" "bash -c 'task infra:wol:eisen'"
  wrapped_check "sh -lc wake task (shell command via -c/-lc flag)" "sh -lc 'task infra:wol:eisen'"
  wrapped_check "python3 -c (script execution via -e/-c flag)" "python3 -c 'print(1)'"
  wrapped_check "bash heredoc (shell execution via heredoc)" $'bash <<\'EOF\'\ntask infra:wol:eisen\nEOF'
  wrapped_check "python3 heredoc (script execution via heredoc)" $'python3 <<\'EOF\'\nprint(1)\nEOF'

  # Drift: ~/.hermes/config.yaml is a seeded copy and is only re-seeded when it
  # is missing or a symlink (modules/user/ai/hermes-user.nix). Compare the two
  # policy lists only, names and globs, never other keys or any value.
  live_cfg="$home/.hermes/config.yaml"
  if [ ! -r "$live_cfg" ]; then
    skip "no readable $live_cfg — config drift unasserted"
  elif ! command -v yq >/dev/null 2>&1; then
    skip "yq not on PATH — config drift unasserted"
  else
    drifted=""
    for path in '.approvals.deny' '.command_allowlist'; do
      want="$(yq -p yaml -o json -r "$path // [] | .[]" "$persona" 2>/dev/null | sort)"
      have="$(yq -p yaml -o json -r "$path // [] | .[]" "$live_cfg" 2>/dev/null | sort)"
      if [ "$want" != "$have" ]; then
        drifted="$drifted $path"
        echo "  drift $path (< repo only, > live only):" >&2
        diff <(printf '%s\n' "$want") <(printf '%s\n' "$have") | grep '^[<>]' | sed 's/^/        /' >&2
      fi
    done
    if [ -z "$drifted" ]; then
      ok "live $live_cfg matches the repo approvals.deny and command_allowlist"
    else
      bad "live config drifted from the repo in:$drifted — fix: mv ~/.hermes/config.yaml ~/.hermes/config.yaml.bak-\$(date +%F) && sudo nixos-rebuild switch --flake ~/Documents/nixconfig#\$(hostname)  (then re-run task checks:hermes; details in docs/hermes-autonomy-runbook.md)"
    fi
  fi
fi
if command -v hermes >/dev/null 2>&1; then
  version_line="$(hermes doctor 2>&1 | grep -m1 'Config version' || true)"
  case "$version_line" in
    *"up to date"*) ok "${version_line#"${version_line%%[![:space:]]*}"}" ;;
    *) bad "hermes reports: ${version_line:-<no config version line>}" ;;
  esac
fi
for f in config.yaml SOUL.md AGENTS.md USER.md MEMORY.md; do
  if [ ! -e "$home/.hermes/$f" ]; then
    warn "$home/.hermes/$f missing"
  elif [ ! -e "$(readlink -f "$home/.hermes/$f")" ]; then
    bad "$home/.hermes/$f is a dangling symlink"
  else
    ok "$home/.hermes/$f resolves"
  fi
done

echo "== handoff loop"
handoff_found=0
for f in "$home/.hermes/handoff.md" "$home/.hermes/HANDOFF.md"; do
  if [ -e "$f" ]; then
    bad "handoff file exists: $f — MEMORY.md forbids a handoff channel"
    handoff_found=1
  fi
done
if [ -d "$home/.hermes/handoffs" ]; then
  bad "handoff directory exists: $home/.hermes/handoffs — MEMORY.md forbids a handoff channel"
  handoff_found=1
fi
[ "$handoff_found" -eq 0 ] && ok "no handoff files"

echo
if [ "$fail" -ne 0 ]; then
  echo "hermes surface: DEFECT(S) above" >&2
  exit 1
fi
echo "hermes surface: clean"
