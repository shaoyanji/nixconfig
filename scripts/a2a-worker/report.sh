#!/usr/bin/env bash
# Post the result of an A2A task as an xs turn. The agent in the worktree runs it.
#
# Usage: BRANCH=<b> COMMITS=<h1,h2> GATE=<result> report.sh <repo>:<id> done|failed
# Exit: 0 posted · 2 bad input · otherwise the xs poster's code
set -uo pipefail

die() { printf 'report: %s\n' "$*" >&2; exit 2; }

[ $# -eq 2 ] || die "usage: report.sh <repo>:<id> done|failed"
subject=$1 outcome=$2
[[ $subject =~ ^[A-Za-z0-9][A-Za-z0-9._-]*:[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "bad subject"
case $outcome in done | failed) ;; *) die "outcome is done or failed" ;; esac
[[ ${BRANCH:-} =~ ^[A-Za-z0-9._/-]*$ ]] || die "bad BRANCH"
[[ ${COMMITS:-} =~ ^[0-9a-f,]*$ ]] || die "COMMITS is comma-separated lowercase hashes"
gate=${GATE:-not run}
[ "${#gate}" -le 300 ] || die "GATE is over 300 characters"
xs=${A2A_WORKER_XS_CMD:-}
[ -n "$xs" ] || die "A2A_WORKER_XS_CMD is not set"

SUBJECT=$subject OUTCOME=$outcome SOURCE=${A2A_AGENT_NAME:-a2a-worker} \
  ACTION="a2a worker $outcome: $subject" RATIONALE="gate: $gate" \
  BRANCH="${BRANCH:-}" COMMITS="${COMMITS:-}" exec "$xs"
