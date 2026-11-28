#!/usr/bin/env bash
# apps-vendors-check.sh — the five EU vendor careers entry points are still five
# distinct https pages, and the rule that counts a page as fetched survives edits.
#
# The 2026-11-24 gap was not a missing board, it was a page nobody fetched: LINBIT,
# B1 Systems, Univention, Open-Xchange and Proxmox publish openings on their own
# sites, and an empty ATS feed for them reads as "no openings". The executable half
# of that gap is `task apps:vendors`, which prints the five entry points.
#
# No gate may fetch them (a check spends no network), so what is proved here is the
# class of drift an edit causes: a row downgraded to http, a mailto address, a
# copy-paste duplicate, a vendor dropped, a name doubled, or the
# unfetched-not-empty rule deleted from the output. Each of those makes the table
# report coverage it does not have, which is the failure the note named.
#
# Usage: apps-vendors-check.sh
#   ROWS=<file>   validate a captured table instead of running the task; this is
#                 the fail-first fixture's seam, and how a drifted table is seeded
#                 without editing apps.yml.
#
# EXIT
#   0  five distinct https entry points and the fetcher rule
#   1  a row or the rule drifted; the offending line is named
#   2  cannot tell: no `task`, an unreadable ROWS file, or the task failed
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 2

rows=${ROWS:-}

if [ -z "$rows" ]; then
  command -v task >/dev/null 2>&1 || {
    echo "apps-vendors: task is not installed" >&2
    exit 2
  }
  # stdout only: go-task echoes the command it ran on stderr, and those echo lines
  # are not rows (they cost this gate a false red the first time it ran).
  tmp=$(mktemp)
  tmp_err=$(mktemp)
  trap 'rm -f "$tmp" "$tmp_err"' EXIT
  if ! task apps:vendors >"$tmp" 2>"$tmp_err"; then
    echo "apps-vendors: task apps:vendors failed" >&2
    sed -n '1,3p' "$tmp_err" >&2
    exit 2
  fi
  rows=$tmp
fi

[ -r "$rows" ] || {
  echo "apps-vendors: cannot read $rows" >&2
  exit 2
}

report=$(awk -F'\t' '
  function bad(msg) { printf "  %s\n", msg; fail = 1 }
  NF == 4 {
    rows++
    name = $1
    url = $4
    if (name == "") bad("row " rows ": the vendor name is empty")
    if (name in seen_name) bad("row " rows ": " name " is listed twice")
    seen_name[name] = 1
    if (url !~ /^https:\/\/[^ \/]+\./) {
      bad("row " rows ": " name " is not an https page: " url)
      next
    }
    host = url
    sub(/^https:\/\//, "", host)
    sub(/\/.*$/, "", host)
    if (host in seen_host)
      bad("row " rows ": " name " shares " host " with " seen_host[host])
    seen_host[host] = name
    next
  }
  NF == 1 && $0 ~ /unfetched, not empty/ { rule = 1; next }
  NF > 0 { bad("line " NR ": expected 4 tab-separated fields, found " NF) }
  END {
    if (rows != 5) bad("expected 5 entry points, the table prints " rows)
    if (!rule) bad("the rule \"a page that needs JavaScript or a mailto application is unfetched, not empty\" is gone")
    exit fail
  }
' "$rows")

if [ -n "$report" ]; then
  echo "apps-vendors: the entry-point table drifted" >&2
  printf '%s\n' "$report" >&2
  exit 1
fi

echo "ok   apps-vendors: five distinct https entry points, fetcher rule present"
