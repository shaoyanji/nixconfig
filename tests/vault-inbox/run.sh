#!/usr/bin/env bash
# Regression fixture for dev:vault:inbox — one file per host per day, curated
# append only, and an unreachable vault fails before any write.
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/vault-inbox.sh"
[ -f "$script" ] || {
  echo "fixture: no script at $script" >&2
  exit 2
}

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
vault="$tmp/vault"
mkdir -p "$vault"

f="$(VAULT_DIR="$vault" HOST=frieren.lan DATE=2026-12-20 SOURCE=agent bash "$script" 'first entry')" || {
  echo "FAIL first write exited non-zero"
  exit 1
}
if [ "$f" = "$vault/inbox/frieren/2026-12-20.md" ] && [ -f "$f" ]; then
  echo "ok   first write creates <vault>/inbox/<host>/<date>.md"
else
  echo "FAIL first write path: $f"
  fail=1
fi
for key in '^source: agent$' '^host: frieren$' '^date: 2026-12-20$' '^status: inbox$' '^tags: \[inbox\]$'; do
  if grep -qE "$key" "$f"; then
    echo "ok   frontmatter has $key"
  else
    echo "FAIL frontmatter missing $key"
    fail=1
  fi
done

VAULT_DIR="$vault" HOST=frieren DATE=2026-12-20 SOURCE=agent bash "$script" 'second entry' >/dev/null || {
  echo "FAIL second write exited non-zero"
  fail=1
}
if grep -q 'first entry' "$f" && grep -q 'second entry' "$f"; then
  echo "ok   second write appends and keeps the first entry"
else
  echo "FAIL second write lost the first entry or did not append"
  fail=1
fi

if VAULT_DIR="$tmp/missing" HOST=frieren DATE=2026-12-20 bash "$script" 'lost' >/dev/null 2>&1; then
  echo "FAIL unreachable vault exited 0"
  fail=1
else
  rc=$?
  if [ "$rc" -eq 2 ] && [ ! -e "$tmp/missing/inbox" ]; then
    echo "ok   unreachable vault exits 2 and writes nothing"
  else
    echo "FAIL unreachable vault rc=$rc or wrote an inbox dir"
    fail=1
  fi
fi

[ "$fail" = 0 ] && echo "vault-inbox:test: all cases pass"
exit "$fail"
