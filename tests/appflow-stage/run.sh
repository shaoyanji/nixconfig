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

# --- a decision prefix outranks the prose that narrates how it was reached ----
# "Rejected … the interview on … did not go forward" names the stage the row left.
# Reading the interview word first re-bucketed a rejected row as an interview, so
# the row read as live work while its status said the opposite (2026-12-09).
rej='Rejected 2026-12-09 — the interview on 2026-12-08 did not go forward'
py_rej=$(python3 - "$sync_py" "$rej" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.stage_of(sys.argv[2]))
PY
)
check "sync.py stage_of(rejected narrating an interview)" "$py_rej" "rejected"
jq_rej=$(jq -cn --arg s "$rej" '$s' | jq -r "$prog stage" 2>/dev/null)
check "apps-db.sh stage(rejected narrating an interview)" "$jq_rej" "rejected"

# The guard must not over-reach: a row that is applied and mentions a booked
# interview is still an interview, because that prose states what comes next.
ap='Applied 2026-12-01 — interview booked for 2026-12-08'
py_ap=$(python3 - "$sync_py" "$ap" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("appflow_sync", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.stage_of(sys.argv[2]))
PY
)
check "sync.py stage_of(applied with a booked interview)" "$py_ap" "interview"
jq_ap=$(jq -cn --arg s "$ap" '$s' | jq -r "$prog stage" 2>/dev/null)
check "apps-db.sh stage(applied with a booked interview)" "$jq_ap" "interview"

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
