#!/usr/bin/env bash
# apps-scout.sh — one scouted lead, written through the pipeline's own columns.
#
# Scouting finds roles a sweep turned up, not applications already sent. The
# table has no family column and no owner column, so a lead maps onto what does
# exist, the same way the mail hub maps the employers it discovers:
#   family  -> origin `scout:<family>` (indexed, and the provenance it is)
#   sweep   -> origin `scout-<sweep>` when --sweep is given: a sweep's rows
#              carry the cycle, not the family, and the family stays on the
#              status line — which is what sweeps 25a..o already wrote
#   summary -> notes (the row's one free-text column)
#   owner   -> the status line, where apps:list and apps:search show it
#   status  -> `lead (scout <family>, owner <owner>)`, which stages as `lead`
# When a real owner column lands, the owner moves there and the status default
# goes back to `lead (scout <family>)`; until then one line says where it is.
#
# Writes go through apps-db.sh, so the stage, the id slug and the API's
# all-keys-required contract stay in one place instead of a second writer here.
#
# Exit 2 = bad input (nothing written). Exit 1 = apps-db could not file the row
# and said why on stderr: the board refused the bearer, or the front did not
# answer. The last line is the write, so its status is this script's status.
set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
db="$root/scripts/task/apps-db.sh"

usage() {
  cat >&2 <<'EOF'
usage: apps-scout.sh --family F --company C --role R --summary S
                     [--owner O] [--status S] [--url U] [--fit 1-5] [--next-action N]
                     [--sweep ID] [--id ID] [--dry]

  --family   devops | sre | platform | infrastructure (required; case-insensitive)
  --sweep    the cycle the row belongs to (2026-11-25p): origin `scout-<sweep>`
  --company  employer as it writes it (required)
  --role     the title on the ad (required)
  --summary  one line: why this role is worth a packet (stored as notes)
  --owner    the lane that follows it up (default agent:apps)
  --status   override the derived status; the stage still follows it
  --url      application URL
  --fit      1-5, the same scale the tracker uses
  --next-action  the one thing this lead needs next; lands with the row, not after it
  --id       reuse a scan's slug instead of the company+role default
  --dry      print the record and write nothing
EOF
}

family=""; company=""; role=""; summary=""
owner="agent:apps"; status=""; url=""; fit=""; id=""; next_action=""; dry=0; sweep=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --family) family=${2:-}; shift 2 ;;
    --company) company=${2:-}; shift 2 ;;
    --role) role=${2:-}; shift 2 ;;
    --summary) summary=${2:-}; shift 2 ;;
    --owner) owner=${2:-}; shift 2 ;;
    --status) status=${2:-}; shift 2 ;;
    --url) url=${2:-}; shift 2 ;;
    --fit) fit=${2:-}; shift 2 ;;
    --next-action) next_action=${2:-}; shift 2 ;;
    --sweep) sweep=${2:-}; shift 2 ;;
    --id) id=${2:-}; shift 2 ;;
    --dry) dry=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "apps-scout: unknown flag $1" >&2; usage; exit 2 ;;
  esac
done

family=$(printf '%s' "$family" | tr '[:upper:]' '[:lower:]')
case "$family" in
  devops | sre | platform | infrastructure) ;;
  infra) family=infrastructure ;;
  "") echo "apps-scout: --family is required" >&2; exit 2 ;;
  *)
    echo "apps-scout: --family '$family' is not devops, sre, platform or infrastructure" >&2
    exit 2
    ;;
esac

for pair in "company:$company" "role:$role" "summary:$summary" "owner:$owner"; do
  [ -n "${pair#*:}" ] || { echo "apps-scout: --${pair%%:*} is required" >&2; exit 2; }
done

# A summary is one line: a newline in notes is a paragraph the row cannot show,
# and the tab the TOON reader splits on would corrupt the record.
summary=$(printf '%s' "$summary" | tr '\n\t' '  ' | sed -E 's/  +/ /g; s/^ //; s/ $//')

# A lead's apply URL is opened by a person or a packet build, so a relative path
# or a mailto: is a dead row: trimmed first, then required to be absolute http(s).
url=$(printf '%s' "$url" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
case "$url" in
  "" | http://* | https://*) ;;
  *)
    echo "apps-scout: --url must be an absolute http(s) URL" >&2
    exit 2
    ;;
esac

if [ -n "$fit" ] && ! [[ "$fit" =~ ^[1-5]$ ]]; then
  echo "apps-scout: --fit must be 1-5" >&2
  exit 2
fi

if [ -n "$sweep" ] && ! [[ "$sweep" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[a-z]?$ ]]; then
  echo "apps-scout: --sweep must look like 2026-11-25p" >&2
  exit 2
fi

origin="scout:$family"
if [ -n "$sweep" ]; then
  origin="scout-$sweep"
fi

if [ -z "$status" ]; then
  if [ -n "$sweep" ]; then status="lead (sweep $sweep, $family, owner $owner)"; else status="lead (scout $family, owner $owner)"; fi
fi

args=(--company "$company" --role "$role" --status "$status" --notes "$summary"
  --origin "$origin")
[ -n "$url" ] && args+=(--apply-url "$url")
[ -n "$fit" ] && args+=(--fit "$fit")
# The next action rides the same write: a lead with no next action is a row
# nobody will move, and a second call is a window where it sits without one.
[ -n "$next_action" ] && args+=(--next-action "$next_action")
[ -n "$id" ] && args+=(--id "$id")
[ "$dry" = 1 ] && args+=(--dry)

FORMAT=${FORMAT:-toon} bash "$db" add "${args[@]}"
