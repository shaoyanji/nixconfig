#!/usr/bin/env bash
# Fixture for scripts/task/apps-scout.sh — the one writer scouted leads go
# through, which had no test of its own.
#
# Everything here runs `--dry`, which apps-db.sh answers before it touches the
# network, so the cases assert the record a sweep would write without needing an
# archive: the origin a sweep gives vs the origin a family gives, the status line
# the owner rides on, the stage the status derives, and the refusals (an unknown
# family, a fit outside 1-5, a sweep id that is not a cycle, a missing summary).
# Two cases run without --dry against a stub board, because the write half is
# what a dry run cannot see: one where the row is filed (and the POST carried the
# board's bearer), one where the board refuses it — and the caller must read the
# refusal rather than the renderer's own empty-input error. That second case is
# the shape a sweep reported as an unexplained exit 1 (2026-12-05).
#
# Coverage is asserted both ways: a case listed in EXPECTED that no longer runs
# fails, and so does a case that runs without being listed.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
scout="$repo/scripts/task/apps-scout.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

for cmd in jq bash python3 curl; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "fixture: $cmd is required" >&2
    exit 2
  }
done
[ -f "$scout" ] || {
  echo "fixture: $scout is missing" >&2
  exit 2
}

EXPECTED=(
  "a sweep carries the cycle as its origin"
  "the family decides the origin without a sweep"
  "infra is spelled infrastructure"
  "the owner rides the status line"
  "a summary is flattened to one line"
  "the next action lands with the row"
  "a url that is not http(s) is refused"
  "the url is trimmed before it is written"
  "a fit outside 1-5 is refused"
  "a sweep that is not a cycle is refused"
  "an unknown family is refused"
  "a missing summary is refused"
  "a dry run needs no archive"
  "a long lead derives the pipeline's id"
  "a scout files the row through the board"
  "a refused write names the board, not the renderer"
)

ran=()
failed=0

# run <case> <argv...> — sets code, out (stdout), err (stderr).
run() {
  local case=$1
  shift
  ran+=("$case")
  code=0
  APPFLOW_API=http://127.0.0.1:9 APPS_DB_WRITE_LOG="$work/writes.log" \
    bash "$scout" "$@" --dry >"$work/out" 2>"$work/err" || code=$?
  out=$(cat "$work/out")
  err=$(cat "$work/err")
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  [ -n "${out:-}" ] && printf '  stdout: %s\n' "$(printf '%s' "$out" | head -c 300)" >&2
  [ -n "${err:-}" ] && printf '  stderr: %s\n' "$(printf '%s' "$err" | head -c 300)" >&2
  failed=1
}

field() { printf '%s' "$out" | jq -r "$1" 2>/dev/null; }

# run_live <case> <argv...> — the same, without --dry, against the stub board.
# FORMAT=json so the record the board answered is readable with jq.
live_run() {
  local case=$1
  shift
  ran+=("$case")
  code=0
  APPFLOW_API="http://127.0.0.1:$port" APPS_WRITE_API="http://127.0.0.1:$port" \
    APPS_WRITE_BEARER=fixture-board-key APPS_DB_WRITE_LOG="$work/writes.log" \
    FORMAT=json bash "$scout" "$@" >"$work/out" 2>"$work/err" || code=$?
  out=$(cat "$work/out")
  err=$(cat "$work/err")
}

lead=(--company "Weflow" --role "Senior Platform Engineer" --summary "Berlin SaaS platform owner")

# The stub board: `ok` files the record it was handed, `403` refuses the way the
# real guard does, and every request is logged with its Authorization header.
port=$(python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
cat >"$work/board.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
mode, log = sys.argv[2], sys.argv[3]

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.end_headers()
        self.wfile.write(b"[]")

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("content-length") or 0))
        with open(log, "a") as f:
            f.write("%s %s %s\n" % (self.path, self.headers.get("authorization"), body.decode()))
        if mode == "403":
            self.send_response(403)
            self.end_headers()
            self.wfile.write(b"<html>403 Forbidden</html>")
            return
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps([json.loads(body or b"{}")]).encode())

HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
board=""
board_log="$work/board.log"
stop_board() { [ -n "$board" ] && kill "$board" 2>/dev/null; board=""; }
start_board() {
  stop_board
  : >"$board_log"
  python3 "$work/board.py" "$port" "$1" "$board_log" &
  board=$!
  for _ in $(seq 1 60); do
    curl -sf -m 1 "http://127.0.0.1:$port/api/application-get" >/dev/null 2>&1 && return 0
    sleep 0.05
  done
  echo "fixture: the stub board did not answer on $port" >&2
  exit 2
}
trap 'stop_board; rm -rf "$work"' EXIT

case="a sweep carries the cycle as its origin"
run "$case" --family platform "${lead[@]}" --sweep 2026-11-25s
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0"
elif [ "$(field .origin)" != "scout-2026-11-25s" ]; then
  fail "$case" "origin $(field .origin)"
elif [ "$(field .status)" != "lead (sweep 2026-11-25s, platform, owner agent:apps)" ]; then
  fail "$case" "status $(field .status)"
elif [ "$(field .stage)" != "lead" ]; then
  # The sweep text used to promise `scouted`; the status the writer derives is
  # `lead (...)`, which stages as lead. This case pins the code's answer.
  fail "$case" "stage $(field .stage), expected lead"
fi

case="the family decides the origin without a sweep"
run "$case" --family SRE "${lead[@]}"
if [ "$code" != 0 ] || [ "$(field .origin)" != "scout:sre" ]; then
  fail "$case" "exit $code origin $(field .origin)"
elif [ "$(field .status)" != "lead (scout sre, owner agent:apps)" ]; then
  fail "$case" "status $(field .status)"
fi

case="infra is spelled infrastructure"
run "$case" --family Infra "${lead[@]}"
if [ "$code" != 0 ] || [ "$(field .origin)" != "scout:infrastructure" ]; then
  fail "$case" "exit $code origin $(field .origin)"
fi

case="the owner rides the status line"
run "$case" --family devops "${lead[@]}" --owner agent:mail --sweep 2026-11-25t
if [ "$code" != 0 ] || [ "$(field .status)" != "lead (sweep 2026-11-25t, devops, owner agent:mail)" ]; then
  fail "$case" "status $(field .status)"
fi

case="a summary is flattened to one line"
run "$case" --family platform --company "Weflow" --role "Senior Platform Engineer" \
  --summary "$(printf 'line one\nline two\ttabbed   spaced')"
notes=$(field .notes)
if [ "$code" != 0 ]; then
  fail "$case" "exit $code"
elif [ "$notes" != "${notes//[$'\n\t']/}" ]; then
  fail "$case" "notes kept a newline or tab: $notes"
elif [ "$notes" != "line one line two tabbed spaced" ]; then
  fail "$case" "notes: $notes"
fi

case="the next action lands with the row"
run "$case" --family platform "${lead[@]}" --next-action "Read the ad, nothing sends before 2026-12-07"
if [ "$code" != 0 ] || [ "$(field .nextAction)" != "Read the ad, nothing sends before 2026-12-07" ]; then
  fail "$case" "nextAction $(field .nextAction)"
fi

case="a url that is not http(s) is refused"
for bad in "jobs/123" "mailto:jobs@example.com" "example.com/jobs/7"; do
  run "$case" --family platform "${lead[@]}" --url "$bad"
  if [ "$code" != 2 ] || ! grep -q "absolute http(s)" <<<"$err" ; then
    fail "$case" "url $bad gave exit $code, stderr $(printf '%s' "$err" | head -c 120)"
  fi
done

case="the url is trimmed before it is written"
run "$case" --family platform "${lead[@]}" --url "  https://example.com/jobs/7  "
if [ "$code" != 0 ] || [ "$(field .applyUrl)" != "https://example.com/jobs/7" ]; then
  fail "$case" "applyUrl [$(field .applyUrl)]"
fi

case="a fit outside 1-5 is refused"
for fit in 0 6 100; do
  run "$case" --family platform "${lead[@]}" --fit "$fit"
  if [ "$code" != 2 ]; then
    fail "$case" "fit $fit gave exit $code, expected 2"
  fi
done

case="a sweep that is not a cycle is refused"
run "$case" --family platform "${lead[@]}" --sweep 25s
if [ "$code" != 2 ] || ! grep -q "must look like" <<<"$err" ; then
  fail "$case" "exit $code, stderr $(printf '%s' "$err" | head -c 120)"
fi

case="an unknown family is refused"
run "$case" --family data "${lead[@]}"
if [ "$code" != 2 ] || ! grep -q "is not devops, sre, platform or infrastructure" <<<"$err" ; then
  fail "$case" "exit $code, stderr $(printf '%s' "$err" | head -c 120)"
fi

case="a missing summary is refused"
run "$case" --family platform --company "Weflow" --role "Senior Platform Engineer"
if [ "$code" != 2 ] || ! grep -q -- "--summary is required" <<<"$err" ; then
  fail "$case" "exit $code, stderr $(printf '%s' "$err" | head -c 120)"
fi

case="a dry run needs no archive"
# The API is a closed port for every case, and this one says so out loud: a dry
# run that reached the archive would fail here instead of printing a record.
run "$case" --family platform "${lead[@]}"
if [ "$code" != 0 ] || [ -z "$(field .id)" ]; then
  fail "$case" "exit $code, record $(printf '%s' "$out" | head -c 120)"
elif [ -s "$work/writes.log" ]; then
  fail "$case" "a dry run wrote to the write log"
fi

case="a long lead derives the pipeline's id"
# The sweep computes its id at 96 characters and passes it as --id; a hand-filed
# lead must land on the same one, or the re-run mints the duplicate the guard is
# there to refuse (HanseMerkur, 2026-12-05, 80 against 96).
want="hansemerkur-versicherungsgruppe-platform-engineer-schwerpunkt-platform-enablement-developer-expe"
run "$case" --family platform --company "HanseMerkur Versicherungsgruppe" \
  --role "Platform Engineer – Schwerpunkt Platform Enablement & Developer Experience" \
  --summary "the one line every row carries"
if [ "$code" != 0 ] || [ "$(field .id)" != "$want" ]; then
  fail "$case" "exit $code id [$(field .id)]"
fi

case="a scout files the row through the board"
start_board ok
live_run "$case" --family platform "${lead[@]}" --sweep 2026-12-05 --id weflow-senior-platform-engineer
if [ "$code" != 0 ]; then
  fail "$case" "exit $code, expected 0"
elif [ "$(field '.[0].id')" != "weflow-senior-platform-engineer" ]; then
  fail "$case" "filed row $(field '.[0].id') from $(printf '%s' "$out" | head -c 200)"
elif ! grep -q '^/api/application-upsert Bearer fixture-board-key ' "$board_log"; then
  fail "$case" "the write did not carry the board's bearer: $(cat "$board_log")"
elif [ "$(awk '$2 == "weflow-senior-platform-engineer"' "$work/writes.log" 2>/dev/null | wc -l | tr -d ' ')" != 1 ]; then
  fail "$case" "the filed row is not in the write log: $(cat "$work/writes.log" 2>/dev/null)"
elif [ "$(field '.[0].stage')" != "lead" ]; then
  fail "$case" "the filed row stages $(field '.[0].stage'), expected lead"
fi
stop_board

case="a refused write names the board, not the renderer"
start_board 403
before=$(wc -l <"$work/writes.log" 2>/dev/null | tr -d ' ' || echo 0)
live_run "$case" --family platform "${lead[@]}" --sweep 2026-12-05 --id weflow-senior-platform-engineer
if [ "$code" != 1 ]; then
  fail "$case" "exit $code, expected 1"
elif ! grep -q 'refused (403)' <<<"$err"; then
  fail "$case" "stderr does not name the refusal: $(printf '%s' "$err" | head -c 200)"
elif grep -qi 'input is empty' <<<"$err"; then
  fail "$case" "the renderer's empty-input error landed on top of the refusal: $(printf '%s' "$err" | head -c 200)"
elif [ "$(wc -l <"$work/writes.log" 2>/dev/null | tr -d ' ' || echo 0)" != "${before:-0}" ]; then
  fail "$case" "a refused write was counted as filed"
fi
stop_board

for case in "${EXPECTED[@]}"; do
  seen=0
  for ran_case in "${ran[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$case" "listed in EXPECTED but never ran"
done
for ran_case in "${ran[@]}"; do
  seen=0
  for case in "${EXPECTED[@]}"; do
    [ "$ran_case" = "$case" ] && seen=1
  done
  [ "$seen" = 1 ] || fail "$ran_case" "ran but is not in EXPECTED"
done

if [ "$failed" != 0 ]; then
  echo "apps-scout: fixture failed" >&2
  exit 1
fi
printf 'ok   apps-scout: %d cases\n' "${#EXPECTED[@]}"
