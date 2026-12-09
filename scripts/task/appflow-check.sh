#!/usr/bin/env bash
# appflow-check.sh — tracker hygiene: duplicate noise, dead prep rows, bare status,
# shared active mail.
#
#   appflow-check.sh   read-only; names every offending row and exits 1
#
# Six states accumulate because nothing else looks for them: a (company, role)
# (an archived row is exempt from the last: `task apps:archive` is the write
# that closes a discovered row whose mail names no requisition)
# pair where no row declares which one is real, a `prep` row whose own status says
# the requisition closed, a status that only repeats its `stage` (or is empty, or
# is a placeholder like "unknown"), a row that holds mail while its role is still
# a placeholder, one mail linked to two applications that are both still
# moving — the shape of a `discovered-*` twin whose company string differs from
# its canonical row, so the pair rule cannot see it — and an applied row with no
# apply_url and no mail that proves the application: the phantom shape the
# template imports write, where a security-code mail proves a flow was started
# but never that it was submitted (appflow-phantom-applied-archival-2026-12-04).
# The first four come from the row list the API serves; the link and proof
# questions are read-only query routes. The fix is never a query — it is
# `task agents:apps:set ID=… STATUS="…"`.
#
# `APPFLOW_ROWS` and `APPFLOW_LINKS` read files instead of the API, which is how
# tests/appflow-status proves every rule can fail without a live archive.
set -euo pipefail

api=${APPFLOW_API:-https://delphi.cloudforest-kardashev.ts.net:8450}

for cmd in curl jq; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "appflow-check: $cmd is required" >&2
    exit 2
  }
done

if [ -n "${APPFLOW_ROWS:-}" ]; then
  body=$(cat "$APPFLOW_ROWS") || {
    echo "appflow-check: cannot read $APPFLOW_ROWS" >&2
    exit 2
  }
else
  body=$(curl -sS --max-time 30 "$api/api/applications?lim=5000") || {
    echo "appflow-check: no answer from $api/api/applications" >&2
    exit 2
  }
fi
case "$body" in
  '['*) ;;
  *)
    echo "appflow-check: the row list did not answer JSON: $(printf '%s' "$body" | head -c 120)" >&2
    exit 2
    ;;
esac

# A row declares itself a duplicate by saying so in the status it carries; that
# is the convention the tracker already uses, so the check reads it rather than
# inventing a column.
report=$(jq -r '
  def declared: ((.status // "") | test("duplicate|merged into"; "i"));
  # `filled` on its own was too wide: "ATS form filled 2026-12-05 (…), no
  # confirmation signal" is a form that was submitted, not a vacancy that
  # closed, and it read seven parked prep rows as dead requisitions (2026-12-09).
  # The token therefore needs a vacancy word in front of it.
  def dead: ((.status // "")
    | test("closed|withdrawn|cancell?ed|\\b410\\b|(no longer|not) (open|available|posted|accepting|active|live)|(role|position|requisition|vacancy|posting|job)\\b[^.;:!?]{0,24}\\bfilled|filled by"; "i"));
  # Bare means the status carries no fact beyond the bucket it already sits in:
  # empty, identical to `stage`, or one of the placeholder tokens a row gets
  # before anyone has read the mail. The tracker derives stage from the status
  # text, so a status with no words is also a stage that cannot survive the next
  # edit.
  def bare: ((.stage // "") as $st
    | ((.status // "") | ascii_downcase | gsub("^\\s+|\\s+$"; "")) as $s
    | ($s == "" or $s == $st or $s == "unknown" or $s == "n/a" or $s == "-"));
  # An active row whose role is still the placeholder the discover rule writes
  # has no requisition to work against: the sync skips such a row by design
  # (`ambiguous-undiscovered`), so the only thing that moves it is a person
  # naming the role. Name it here instead of letting it sit at applied.
  def unnamed: ((.stage // "") as $st
    | ((.role // "") | ascii_downcase) as $r
    | (($st == "prep" or $st == "applied" or $st == "screening" or $st == "interview"
        or $st == "manual" or $st == "contacted") and $r == "undiscovered"));
  # A row that holds mail has the evidence to name a requisition, so a placeholder
  # role beside linked mail means nobody read it. A declared duplicate is exempt:
  # the canonical row owns the role, and a provenance stub for three requisitions
  # at once has no single role to name.
  # An archived row is the answer the archive writes for a phantom-applied
  # row: the mail proved the row exists and nothing named the requisition, so
  # the placeholder is the remaining truth rather than a gap to fill. The row
  # stops asking a person for a role the mail never named; a parked or applied
  # placeholder is still a gap, because nothing records why it was set aside.
  def archived: ((.status // "") | test("^archived"; "i"));
  def unresolved_mail: ((.linkedMail // 0) > 0
    and (((.role // "") | ascii_downcase) | (. == "undiscovered" or . == "unknown" or . == ""))
    and (declared | not) and (archived | not));
  . as $rows
  | ([$rows[] | select((.stage // "") == "prep") | select(dead)]) as $deadprep
  | ([$rows[] | select(bare)]) as $bare
  | ([$rows[] | select(unnamed)]) as $unnamed
  | ([$rows[] | select(unresolved_mail)]) as $unresolved
  # A declared row is off the list, not the whole group: `all(.[]; declared | not)`
  # skipped any group that held one stamp, so declaring the first duplicate hid
  # the second (HanseMerkur held a stamped stub and two live rows, 2026-12-05).
  | ([$rows | group_by([.company, .role])[]
      | [.[] | select(declared | not)]
      | select(length > 1)]) as $pairs
  | [
      "total=\($rows | length)",
      "prep=\([$rows[] | select((.stage // "") == "prep")] | length)",
      "pairs=\($pairs | length)",
      "deadprep=\($deadprep | length)",
      "bare=\($bare | length)",
      "unnamed=\($unnamed | length)",
      "unresolved=\($unresolved | length)",
      ($pairs[] | "PAIR \(.[0].company) · \(.[0].role) (\(length) rows: \([.[].id] | join(", ")))"),
      ($deadprep[] | "DEAD \(.id) — \((.status // "")[0:72])"),
      ($bare[] | "BARE \(.id) — stage=\(.stage) status=\((.status // "(empty)")[0:56])"),
      ($unnamed[] | "UNNAMED \(.id) — stage=\(.stage) role=\(.role)"),
      ($unresolved[] | "UNRESOLVED \(.id) — role=\(.role) mail=\(.linkedMail // 0)")
    ] | .[]
' <<<"$body")

total=$(sed -n 's/^total=//p' <<<"$report")
prep=$(sed -n 's/^prep=//p' <<<"$report")
pairs=$(sed -n 's/^pairs=//p' <<<"$report")
deadprep=$(sed -n 's/^deadprep=//p' <<<"$report")
bare=$(sed -n 's/^bare=//p' <<<"$report")
unnamed=$(sed -n 's/^unnamed=//p' <<<"$report")
unresolved=$(sed -n 's/^unresolved=//p' <<<"$report")

# One mail, two applications, both still moving: a twin that never declared
# itself, which is how `discovered-materna` sat at `screening` beside its
# canonical row. Answered by the read-only query route the tracker publishes.
link_q="select am.message_id, count(distinct a.id) as apps
        from application_mail am join applications a on a.id = am.application_id
        where a.stage in ('prep','applied','screening','interview','manual','contacted')
        group by 1 having count(distinct a.id) > 1
        order by 2 desc"
if [ -n "${APPFLOW_LINKS:-}" ]; then
  links=$(cat "$APPFLOW_LINKS") || {
    echo "appflow-check: cannot read $APPFLOW_LINKS" >&2
    exit 2
  }
else
  links=$(curl -sS --max-time 30 -X POST -H 'content-type: application/json' \
    -d "$(jq -nc --arg q "$link_q" '{q:$q}')" "$api/api/pipeline-sql") || {
    echo "appflow-check: no answer from $api/api/pipeline-sql" >&2
    exit 2
  }
fi
case "$links" in
  '['*) ;;
  *)
    echo "appflow-check: the link query did not answer JSON: $(printf '%s' "$links" | head -c 160)" >&2
    exit 2
    ;;
esac
shared=$(jq 'length' <<<"$links")

# An applied row with no apply_url must hold mail that proves the application
# happened — anything but a security-code mail, which only proves a flow was
# started. The rows feed knows the url; only SQL knows the subjects.
proof_q="select a.id, count(e.message_id) filter (where e.subject !~* 'security code') as proof
        from applications a
        left join application_mail am on am.application_id = a.id
        left join emails e on e.message_id = am.message_id
        where a.stage = 'applied' and (a.apply_url is null or a.apply_url = '')
        group by a.id"
if [ -n "${APPFLOW_PROOF:-}" ]; then
  proof=$(cat "$APPFLOW_PROOF") || {
    echo "appflow-check: cannot read $APPFLOW_PROOF" >&2
    exit 2
  }
else
  proof=$(curl -sS --max-time 30 -X POST -H 'content-type: application/json' \
    -d "$(jq -nc --arg q "$proof_q" '{q:$q}')" "$api/api/pipeline-sql") || {
    echo "appflow-check: no answer from $api/api/pipeline-sql" >&2
    exit 2
  }
fi
case "$proof" in
  '['*) ;;
  *)
    echo "appflow-check: the proof query did not answer JSON: $(printf '%s' "$proof" | head -c 160)" >&2
    exit 2
    ;;
esac

# The rows list does not carry apply_url at all, so the url-less filter can
# only live in SQL — the proof answer is already exactly the url-less applied
# rows, and what remains here is naming the ones with zero proving mail.
unproven=$(jq '[.[] | select((.proof // 0) == 0) | (.id // .application_id)]' <<<"$proof")
unproven_n=$(jq 'length' <<<"$unproven")

# An API that answers an empty list would pass every assertion below.
if [ "${total:-0}" -eq 0 ]; then
  echo "appflow-check: the API answered an empty pipeline — refusing to pass a vacuous check" >&2
  exit 2
fi

fail=0
if [ "$pairs" -eq 0 ]; then
  echo "ok   $total applications, every duplicate pair declares its canonical row"
else
  echo "FAIL $pairs undeclared duplicate pair(s):" >&2
  sed -n 's/^PAIR //p' <<<"$report" | sed 's/^/       /' >&2
  fail=1
fi

if [ "$deadprep" -eq 0 ]; then
  echo "ok   $prep prep rows, none on a closed or filled requisition"
else
  echo "FAIL $deadprep prep row(s) whose status says the requisition is dead:" >&2
  sed -n 's/^DEAD //p' <<<"$report" | sed 's/^/       /' >&2
  fail=1
fi

if [ "$bare" -eq 0 ]; then
  echo "ok   every status says more than its stage"
else
  echo "FAIL $bare application(s) whose status repeats its stage, is empty, or is a placeholder:" >&2
  sed -n 's/^BARE //p' <<<"$report" | sed 's/^/       /' >&2
  fail=1
fi

if [ "$unnamed" -eq 0 ]; then
  echo "ok   every active application names a role"
else
  echo "FAIL $unnamed active application(s) whose role is still the undiscovered placeholder:" >&2
  sed -n 's/^UNNAMED //p' <<<"$report" | sed 's/^/       /' >&2
  fail=1
fi

if [ "$unresolved" -eq 0 ]; then
  echo "ok   every application that holds mail names a role"
else
  echo "FAIL $unresolved row(s) with linked mail and a placeholder role:" >&2
  sed -n 's/^UNRESOLVED //p' <<<"$report" | sed 's/^/       /' >&2
  fail=1
fi

if [ "$shared" -eq 0 ]; then
  echo "ok   no mail linked to two applications that are both still moving"
else
  echo "FAIL $shared message(s) linked to more than one active application:" >&2
  jq -r '.[] | "       \((.messageId // .message_id)[0:64]) → \(.apps) active rows"' <<<"$links" >&2
  fail=1
fi

if [ "$unproven_n" -eq 0 ]; then
  echo "ok   every url-less applied row holds mail that proves the application"
else
  echo "FAIL $unproven_n applied row(s) with neither apply_url nor proving mail (security codes do not prove submission):" >&2
  jq -r '.[] | "       \(.)"' <<<"$unproven" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "FAIL: tracker hygiene — close, dedupe or relink the rows above (task agents:apps:set)." >&2
  exit 1
fi
echo "PASS: no duplicate noise, no dead prep row, no bare status, no unnamed role, no mail on an unclassified row, no shared active mail, no unproven applied row."
