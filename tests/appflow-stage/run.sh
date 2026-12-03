#!/usr/bin/env bash
# Fixture for the twin stage rule: "Duplicate of X" must classify to stage
# `duplicate` in both halves — sync.py's stage_of and the jq mirror inside
# apps-db.sh. The upsert writes stage duplicate for a merged row, so with no
# branch a status rewrite reclassified the row back to `other`: the drift the
# twin-rule headers in both files warn about.
#
# The jq half is not copied here — it is extracted from apps-db.sh itself, so
# the fixture tests the shipped rule rather than a transcription of it.
#
# Exit: 0 both halves agree, 1 a half regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
db="$repo/scripts/task/apps-db.sh"
sync_py="$repo/modules/plugins/appflow/sync.py"

for cmd in jq python3 sed; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "fixture: $cmd is required" >&2
    exit 2
  }
done

fail=0
note() { printf '  %-4s %s\n' "$1" "$2"; }
check() { if [ "$2" = "$3" ]; then note ok "$1"; else note FAIL "$1 (got $2, wanted $3)"; fail=1; fi; }

# --- python half: stage_of ---------------------------------------------------
py_got=$(python3 - "$sync_py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.stage_of("Duplicate of Acme — merged into open-row"))
PY
)
check "sync.py stage_of(Duplicate of X)" "$py_got" "duplicate"

# --- jq half: the mirror extracted from apps-db.sh ---------------------------
prog=$(sed -n "/^stage='def stage:/,/end;'/p" "$db" | sed "1s/^stage='//" | sed "\$s/'\$//")
[ -n "$prog" ] || {
  echo "fixture: the stage definition no longer extracts from apps-db.sh" >&2
  exit 2
}
jq_got=$(printf '%s\n' '"Duplicate of Acme — merged into open-row"' | jq -r "$prog stage" 2>/dev/null)
check "apps-db.sh stage(Duplicate of X)" "$jq_got" "duplicate"

# --- the neighbours hold: no branch may eat another stage --------------------
py_prep=$(python3 - "$sync_py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.stage_of("Packet ready — nothing sent"))
PY
)
check "sync.py stage_of(packet) unchanged" "$py_prep" "prep"
jq_prep=$(printf '%s\n' '"Packet ready — nothing sent"' | jq -r "$prog stage" 2>/dev/null)
check "apps-db.sh stage(packet) unchanged" "$jq_prep" "prep"

if [ "$fail" = 1 ]; then echo "appflow stage fixture: a case does not hold"; exit 1; fi
echo "appflow stage fixture: every case holds"
