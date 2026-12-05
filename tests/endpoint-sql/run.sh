#!/usr/bin/env bash
# Fixture for `task checks:email:endpoints` (scripts/task/endpoint-sql-parse.py).
#
# The gate's whole value is that it fails on a file PostgreSQL refuses, and the
# four refusals cannot all be produced from the real tree without breaking it: a
# column the schema does not have, a syntax error, two statements in one route,
# and a schema that cannot apply. Each is a scratch `modules/` tree handed to the
# gate through ENDPOINT_SQL_ROOT, so the fixture proves the gate fires rather
# than that the repo is currently clean. The last case is the vacuous pass: a tree
# with a schema but no route must be `cannot tell` (exit 2), never green.
#
# Coverage is asserted both ways — every EXPECTED case must run, and every case
# that runs must be listed — so deleting a case cannot pass as a smaller suite.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$repo/scripts/task/endpoint-sql-parse.py"

for cmd in python3 psql initdb pg_ctl; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "fixture: $cmd is required (the gate parses with PostgreSQL)" >&2
    exit 2
  }
done
[ -f "$gate" ] || {
  echo "fixture: $gate is missing" >&2
  exit 2
}

EXPECTED=(
  "a tree that parses passes"
  "an unknown column fails"
  "a syntax error fails"
  "two statements in one route fails"
  "a schema that cannot apply fails"
  "a tree with no route is cannot-tell"
)

fail=0
ran=()

# One scratch tree per case: `modules/mail/schema.sql` creates the table and
# `modules/mail/endpoints/<name>.sql` is the route under judgement.
tree() {
  local dir
  dir=$(mktemp -d)
  mkdir -p "$dir/modules/mail/endpoints"
  cat >"$dir/modules/mail/schema.sql" <<'SQL'
create table emails (
  message_id text primary key,
  sender text,
  labels text[]
);
SQL
  printf '%s\n' "$dir"
}

route() {
  printf '%s\n' "$2" >"$1/modules/mail/endpoints/$3"
}

# run NAME TREE WANT_PATTERN — a case's exit code and, when a pattern is given,
# the words its failure has to say. A gate that exits 1 without naming the file
# is not a gate an operator can act on.
run() {
  local name=$1 root=$2 want=$3 pattern=${4:-} out got
  out=$(ENDPOINT_SQL_ROOT="$root" python3 "$gate" 2>&1)
  got=$?
  ran+=("$name")
  if [ "$got" -ne "$want" ]; then
    echo "FAIL $name — exit $got, wanted $want" >&2
    printf '%s\n' "$out" | sed 's/^/       /' >&2
    fail=1
    return
  fi
  if [ -n "$pattern" ] && ! printf '%s\n' "$out" | grep -q -- "$pattern"; then
    echo "FAIL $name — the failure does not say what broke (wanted: $pattern)" >&2
    printf '%s\n' "$out" | sed 's/^/       /' >&2
    fail=1
    return
  fi
  printf 'ok   %s\n' "$name"
}

clean=$(tree)
route "$clean" "-- HTTP GET
-- newest first
select e.message_id, e.sender from emails e where e.sender is not null;" newest.sql

unknown_column=$(tree)
route "$unknown_column" "-- HTTP GET
-- a column the schema does not have: the 2026-12-05 shape
select e.message_id, e.body_txt from emails e;" body.sql

syntax=$(tree)
route "$syntax" "-- HTTP GET
-- an unclosed paren
select e.message_id from emails e where (e.sender is not null;" broken.sql

two=$(tree)
route "$two" "-- HTTP GET
-- two statements in one file: NpgsqlRest publishes the first and drops the rest
select 1 as a;
select 2 as b;" both.sql

bad_schema=$(tree)
route "$bad_schema" "-- HTTP GET
select e.message_id from emails e;" newest.sql
printf '%s\n' "create table emails (message_id text primary key," >"$bad_schema/modules/mail/schema.sql"

empty=$(mktemp -d)
mkdir -p "$empty/modules/mail"
printf '%s\n' "create table t (a int);" >"$empty/modules/mail/schema.sql"

run "a tree that parses passes" "$clean" 0
run "an unknown column fails" "$unknown_column" 1 'body_txt does not exist'
run "a syntax error fails" "$syntax" 1 'syntax error'
run "two statements in one route fails" "$two" 1 'more than one statement'
run "a schema that cannot apply fails" "$bad_schema" 1 'schema does not apply'
run "a tree with no route is cannot-tell" "$empty" 2 'not a pass'

for d in "$clean" "$unknown_column" "$syntax" "$two" "$bad_schema" "$empty"; do
  rm -rf "$d"
done

for name in "${EXPECTED[@]}"; do
  printf '%s\n' "${ran[@]}" | grep -qxF "$name" || {
    echo "FAIL $name never ran — a listed case that is gone is a smaller suite" >&2
    fail=1
  }
done
for name in "${ran[@]}"; do
  printf '%s\n' "${EXPECTED[@]}" | grep -qxF "$name" || {
    echo "FAIL $name ran but is not listed in EXPECTED" >&2
    fail=1
  }
done

if [ "$fail" -ne 0 ]; then
  echo "FAIL: the endpoint parse gate does not fire on every class it claims." >&2
  exit 1
fi
echo "PASS: the gate fires on ${#ran[@]} cases — bad column, syntax, two statements, bad schema, no route — and passes a clean tree."
