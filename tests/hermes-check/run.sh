#!/usr/bin/env bash
# Regression fixture for the paused-cron allowlist in scripts/task/hermes-check.sh
# (scripts/task/lib/hermes-paused.sh).
#
# What it pins:
#   * a paused job that nothing lists is still a defect (check exits 1, names the
#     id and the exact resume command);
#   * an id or a name in the paused-ok file, or in HERMES_CHECK_PAUSED_OK
#     (space or comma separated), turns that job into an `ok` line;
#   * `#` comments and blank lines in the file are ignored, and a commented-out
#     id does not allow anything;
#   * one listed job does not excuse another paused job;
#   * `enabled: false` counts as paused, the same as `state: paused`.
#
# Runs the whole check under a fake HOME with no hermes on the stub PATH, so the
# runtime sections skip and only the cron section decides the exit code. Needs jq.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
check="$repo/scripts/task/hermes-check.sh"

[ -f "$check" ] || { echo "fixture: $check missing" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "fixture: jq not on PATH" >&2; exit 2; }

fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

home="$tmp/home"
mkdir -p "$home/.hermes/cron" "$home/.config/hermes"
cat >"$home/.hermes/cron/jobs.json" <<'JSON'
{"jobs": [
  {"id": "aaa111", "name": "pane-idle-watch", "state": "paused"},
  {"id": "bbb222", "name": "nightly-digest", "enabled": false},
  {"id": "ccc333", "name": "healthy", "enabled": true, "state": "scheduled"}
]}
JSON
okfile="$home/.config/hermes/paused-ok"

stubbin="$tmp/bin"
mkdir -p "$stubbin"
for cmd in bash sh env jq awk grep sed cat head tail tr wc sort uniq cut dirname basename id hostname date mktemp rm cp mv ln mkdir readlink python3 stat ls find xargs; do
  if p="$(command -v "$cmd" 2>/dev/null)"; then
    ln -sf "$p" "$stubbin/$cmd"
  fi
done

# run [ENV...]: the check under the fake HOME; prints output, sets rc.
run() {
  out="$(env -u HERMES_CHECK_PAUSED_OK -u HERMES_CHECK_PAUSED_OK_FILE \
    PATH="$stubbin" HOME="$home" "$@" bash "$check" 2>&1)"
  rc=$?
}

# 1. nothing listed: both paused jobs fail, with the resume command.
rm -f "$okfile"
run
if [ "$rc" -eq 1 ] && grep -q 'paused job(s):.*aaa111/pane-idle-watch' <<<"$out" \
  && grep -q 'bbb222/nightly-digest' <<<"$out" \
  && grep -q 'hermes cron resume <id>' <<<"$out"; then
  ok "unlisted paused jobs fail and cite hermes cron resume"
else
  bad "unlisted paused jobs did not fail as expected (rc=$rc)"; echo "$out"
fi

# 2. both listed (one by id, one by name, with comments and blanks): clean.
cat >"$okfile" <<'EOF'
# intentionally paused

aaa111   # the steward, paused while I travel
nightly-digest
EOF
run
if [ "$rc" -eq 0 ] && grep -q 'paused on purpose.*aaa111/pane-idle-watch' <<<"$out" \
  && grep -q 'bbb222/nightly-digest' <<<"$out" && ! grep -q 'paused job(s)' <<<"$out"; then
  ok "ids and names in the paused-ok file are allowed"
else
  bad "paused-ok file did not allow both jobs (rc=$rc)"; echo "$out"
fi

# 3. one listed, the other still fails.
printf 'aaa111\n' >"$okfile"
run
if [ "$rc" -eq 1 ] && grep -q 'paused job(s): bbb222/nightly-digest' <<<"$out" \
  && grep -q 'paused on purpose.*aaa111' <<<"$out"; then
  ok "a listed job does not excuse another paused job"
else
  bad "partial allowlist case regressed (rc=$rc)"; echo "$out"
fi

# 4. a commented-out id allows nothing.
printf '# aaa111\n# bbb222\n' >"$okfile"
run
if [ "$rc" -eq 1 ] && grep -q 'aaa111' <<<"$out" && ! grep -q 'paused on purpose' <<<"$out"; then
  ok "a commented-out id allows nothing"
else
  bad "commented-out ids were honored (rc=$rc)"; echo "$out"
fi

# 5. env var, comma and space separated, no file.
rm -f "$okfile"
run HERMES_CHECK_PAUSED_OK="aaa111, nightly-digest"
if [ "$rc" -eq 0 ] && grep -q 'paused on purpose' <<<"$out"; then
  ok "HERMES_CHECK_PAUSED_OK allows ids and names (comma and space)"
else
  bad "HERMES_CHECK_PAUSED_OK was not honored (rc=$rc)"; echo "$out"
fi
run HERMES_CHECK_PAUSED_OK="aaa111,bbb222"
[ "$rc" -eq 0 ] && ok "comma-only env list allows both ids" || { bad "comma-only env list failed (rc=$rc)"; echo "$out"; }

# 6. HERMES_CHECK_PAUSED_OK_FILE moves the file.
alt="$tmp/alt-ok"
printf 'aaa111\nbbb222\n' >"$alt"
run HERMES_CHECK_PAUSED_OK_FILE="$alt"
[ "$rc" -eq 0 ] && ok "HERMES_CHECK_PAUSED_OK_FILE overrides the default path" || { bad "alt file not honored (rc=$rc)"; echo "$out"; }

# 7. a partial id is not a match.
run HERMES_CHECK_PAUSED_OK="aaa,bbb"
[ "$rc" -eq 1 ] && ok "a partial id does not match" || { bad "partial id matched (rc=$rc)"; echo "$out"; }

# 8. no paused job: the plain ok line, even with a file present.
cat >"$home/.hermes/cron/jobs.json" <<'JSON'
{"jobs": [{"id": "ccc333", "name": "healthy", "enabled": true}]}
JSON
printf 'aaa111\n' >"$okfile"
run
if [ "$rc" -eq 0 ] && grep -q 'no paused jobs (1 scheduled)' <<<"$out"; then
  ok "no paused job prints the plain ok line"
else
  bad "clean cron case regressed (rc=$rc)"; echo "$out"
fi

# 9. an empty name or id must not match the blank line of an empty token list.
cat >"$home/.hermes/cron/jobs.json" <<'JSON'
{"jobs": [{"id": "ddd444", "name": "", "enabled": false}, {"id": "", "name": "unnamed-id", "state": "paused"}]}
JSON
rm -f "$okfile"
run
if [ "$rc" -eq 1 ] && grep -q 'paused job(s):.*ddd444' <<<"$out" && ! grep -q 'paused on purpose' <<<"$out"; then
  ok "empty name or id does not match an empty allowlist"
else
  bad "empty name/id slipped through with no allowlist (rc=$rc)"; echo "$out"
fi
printf 'other\n' >"$okfile"
run
if [ "$rc" -eq 1 ] && ! grep -q 'paused on purpose' <<<"$out"; then
  ok "empty name or id does not match a non-empty allowlist"
else
  bad "empty name/id slipped through with an allowlist (rc=$rc)"; echo "$out"
fi

echo
if [ "$fail" -ne 0 ]; then
  echo "hermes-check fixture: FAILED" >&2
  exit 1
fi
echo "hermes-check fixture: ok"
