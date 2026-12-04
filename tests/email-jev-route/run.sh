#!/usr/bin/env bash
# Offline unit/fixture tests for scripts/task/email-jev-route.py.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
python3 "$here/test_email_jev_route.py"
for sql in thread-context jev-candidates; do
  [ -s "$repo/modules/services/email-archive-endpoints/$sql.sql" ] || { echo "missing $sql.sql" >&2; exit 1; }
done
grep -q "array\['sent'\]" "$repo/modules/services/email-archive-endpoints/thread-context.sql" || { echo "thread-context does not filter sent labels" >&2; exit 1; }
grep -q "application_mail" "$repo/modules/services/email-archive-endpoints/thread-context.sql" || { echo "thread-context does not join applications" >&2; exit 1; }
grep -q "t.tier in ('review', 'action')" "$repo/modules/services/email-archive-endpoints/jev-candidates.sql" || { echo "jev-candidates does not bound unresolved review/action mail" >&2; exit 1; }
grep -q "own_address" "$repo/modules/services/email-archive-endpoints/thread-context.sql" || { echo "thread-context derives no own addresses for relay-sent mail" >&2; exit 1; }
grep -q "own_address" "$repo/modules/services/email-archive-endpoints/jev-candidates.sql" || { echo "jev-candidates does not exclude own outbound mail" >&2; exit 1; }
echo "email-jev-route:test: all cases pass"
