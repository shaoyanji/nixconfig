#!/usr/bin/env bash
# apps-db.sh — the job pipeline through the archive API (Postgres on delphi).
#
# The database is the source of truth (`86bdb73b`); the workflow checkout at
# /srv/data/projects/antigravity-application-workflow is retired as a source and
# its applications.json is a historical copy. This wrapper exists so `task
# apps:*` reads and writes the rows from any tailnet host, instead of a checkout
# only frieren has.
#
# `stage` mirrors `stage_of` in modules/plugins/appflow/sync.py, because the
# endpoint takes the bucket rather than deriving it. Changing one without the
# other is the drift this comment exists to make visible.
#
# Usage: apps-db.sh <list|search|get|update|upsert|link|unlink|dedupe|overview|queue|export|status|query|doctor> …
set -euo pipefail

# TOON is the agent boundary: FORMAT=toon|json makes a read verb emit the
# record itself instead of the terminal table, and `upsert` accepts a TOON
# record where a JSON one was expected (toon-io.sh is the shared contract).
# shellcheck source=toon-io.sh
. "$(dirname "${BASH_SOURCE[0]}")/toon-io.sh"

api=${APPFLOW_API:-https://delphi.cloudforest-kardashev.ts.net:8450}
# The bare name resolves only where MagicDNS and an ssh alias both carry it;
# the tailnet FQDN answers from every client.
delphi_host=${DELPHI_HOST:-delphi.cloudforest-kardashev.ts.net}

# Writes do not go to the archive base: its own POST routes 404 while the four
# write routes are proxied behind the board's bearer (modules/services/
# appflow-board.nix), and the board listens on loopback only, so the default is
# right on delphi and needs APPS_WRITE_API on every other client.
#
# The guard tests one header and nothing else — `Authorization: Bearer <key>`
# against the sops `appflow-board-bearer` — and answers 403 to a request without
# it. So the key is read here, once, on the first write: making every lane export
# APPS_WRITE_BEARER first is the step that gets forgotten, and the board's 403
# then reads as a broken transport rather than a missing credential (a scout
# write, 2026-12-05). APPS_WRITE_BEARER wins when it is set; set it to the empty
# string to send no header, which is what a deliberate 403 probe wants.
write_api=${APPS_WRITE_API:-http://127.0.0.1:8462}
write_bearer=${APPS_WRITE_BEARER:-}
board_bearer() {
  # paths.sh is the one file that names the secrets file, and sops holds the only
  # copy of the key. Silence on failure: the refused write reports the 403.
  [ -r "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh" ] || return 1
  (
    . "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
    secret_get '["appflow-board-bearer"]'
  )
}
write_post() {
  local auth=() out code
  if [ -z "$write_bearer" ] && [ -z "${APPS_WRITE_BEARER+set}" ]; then
    write_bearer=$(board_bearer 2>/dev/null) || write_bearer=""
  fi
  [ -n "$write_bearer" ] && auth=(-H "authorization: Bearer $write_bearer")
  out=$(mktemp) || { echo "apps-db: cannot make a temp file for the write" >&2; return 1; }
  # No -f: the status code is the message, and the body is kept for the ones
  # that are not a refusal.
  code=$(curl -sS -m 20 -X POST -H 'content-type: application/json' "${auth[@]}" \
    -d @- -o "$out" -w '%{http_code}' "$write_api/api/$1") || code=000
  case $code in
    2*)
      cat "$out"
      rm -f "$out"
      return 0
      ;;
    401 | 403)
      if [ -n "$write_bearer" ]; then
        echo "apps-db: $1 was refused ($code) with a bearer sent — it is not the board's appflow-board-bearer: a stale APPS_WRITE_BEARER shadows sops, so unset it to read the key again" >&2
      else
        echo "apps-db: $1 was refused ($code) with no bearer — the write routes take one header, 'Authorization: Bearer <sops appflow-board-bearer>', and it could not be read here: set APPS_WRITE_BEARER, or run where the secrets submodule is checked out" >&2
      fi
      rm -f "$out"
      return 1
      ;;
    *)
      echo "apps-db: the write front did not answer $1 (HTTP ${code:-000} at ${write_api}) — check APPS_WRITE_API" >&2
      if [ -s "$out" ]; then head -c 300 "$out" >&2; echo >&2; fi
      rm -f "$out"
      return 1
      ;;
  esac
}
verb=${1:-help}
if [ "$#" -gt 0 ]; then shift; fi

# The twin of `stage_of` in modules/plugins/appflow/sync.py, including its guard:
# a status is prose, so the stage word appears as often as the thing the row is
# not ("lead — … there is no interview"). Negated and historical clauses are
# subtracted before the interview rule reads the text; changing one without the
# other is the drift this header warns about.
stage='def stage:
  ( . // "" | ascii_downcase ) as $s
  | ( $s
      | gsub("\\b(no|not|never|without|kein(e|en|er|em|es)?|ohne|nicht)\\b(\\s+[^\\s.;:!?]+){0,3}\\s+(interview\\w*|vorstellungsgespr\\w*|einladung\\w*|invit\\w*|trial\\w*|warteliste|probearbeit)"; " ")
      | gsub("(previous|prior|earlier) (stage|status|bucket)\\b[^.;:!?]{0,120}"; " ")
      | gsub("(stage|status) (came|comes|was) from\\b[^.;:!?]{0,120}"; " ")
    ) as $p
  # A decision prefix outranks the prose: "Rejected 2026-12-09 — the interview on
  # 2026-12-08 did not go forward" names the stage it left, not the one it is in,
  # and `rejected` is terminal. Reading the prose first re-bucketed such a row as
  # an interview on 2026-12-09, silently, while the status said otherwise.
  | if ($s | startswith("rejected")) then "rejected"
    elif ($p | test("\\binterview|\\btrial\\b|\\bwarteliste")) then "interview"
    elif (($s | startswith("applied")) or ($s | startswith("application received"))) then "applied"
    elif (($s | startswith("lead")) or ($s | startswith("rezi"))) then "lead"
    elif ($s | startswith("scout")) then "scouted"
    elif ($s | startswith("park")) then "parked"
    elif (($s | test("screening")) or ($s | test("follow-up required"))) then "screening"
    elif ($s | startswith("manual")) then "manual"
    elif ($s | startswith("contacted")) then "contacted"
    elif ($s | startswith("duplicate")) then "duplicate"
    elif ($s | test("draft|packet|\\bjd\\b")) then "prep"
    else "other" end;'


# Every transport probe is bounded: a client that lacks a piece answers no in a
# few seconds, instead of sitting on Tailscale's interactive check until the
# shell gives up (measured 2026-11-16: 240 s on a single apps:query).
pg_local() { PGCONNECT_TIMEOUT=3 psql -w -d email_archive -Atc 'select 1' >/dev/null 2>&1; }
ssh_ok() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 8 ssh "${ssh_opts[@]}" "$delphi_host" true >/dev/null 2>&1
  else
    ssh "${ssh_opts[@]}" "$delphi_host" true >/dev/null 2>&1
  fi
}
ssh_opts=(-o BatchMode=yes -o NumberOfPasswordPrompts=0 -o ConnectTimeout=5)

rows() {
  # A terminal table, but a pipe still works: `column` only formats when present.
  if command -v column >/dev/null 2>&1; then
    column -t -s $'\t'
  else
    cat
  fi
}

usage() {
  cat >&2 <<'EOF'
usage: apps-db.sh <verb> [args]

  list                     every tracked application, newest activity first
  archive [<id>] [--send]  phantom-applied rows: an active row whose role is still
                           the `undiscovered` placeholder, closed only with the
                           mail proof behind it. Dry unless --send, and a row
                           with no linked mail is named and left alone
  dedupe [--keep <id>]… [--send]
                           the identical-requisition pairs `task checks:appflow`
                           refuses: same (company, role), no row declared. A
                           single mailed row wins its group; a group with no
                           mail is a decision, so --keep names the survivor.
                           Dry unless --send, all-or-nothing, and a row holding
                           more mail than the survivor is never stamped
  search <company|words…>  an employer name resolves against `company` first, so a
                           legal suffix or a city ("B1 Systems GmbH") still finds
                           the row; a free-text query falls back to every word
                           appearing over id, company, role, status, next action
  get <id>                 one record and the mail linked to it
  link <message-id> <application-id> [--matched-by M] [--confidence C] [--send]
                           attach a message its mail proves and no rule
                           re-derives; dry unless --send, and a link that
                           already exists is refused because re-posting it
                           only rewrites its class (apps:relink does that)
  unlink --report          the twin rows: one mail linked to two applications
                           that are both still moving, with the evidence for
                           picking which link is wrong
  unlink <message-id> <application-id> [--send]
                           sever one link; dry unless --send, and a cut that
                           names no existing link is refused as a typo
  update <id> --status S [--next-action N] [--role R]
                           one of --expect-stage <stage> | --if-status <12 hex
                           of sha256(current status)> | --force, plus [--dry].
                           A write that names nothing it expects is refused, and
                           more than APPS_DB_WRITE_MAX (50) writes in ten minutes
                           is refused as a loop. APPFLOW_ROWS=<file> reads the
                           current row from a fixture instead of the API.
  add --company C --role R [--id slug] [--apply-url U] [--status S] [--next-action N]
                             [--notes N] [--category C] [--language L] [--origin O] [--fit 0-100|1-5]
                           a new id needs no guard; --id naming an existing row is an
                           overwrite, so it takes --expect-stage <stage> or --if-status
                           <12 hex>, --expect-absent (refused when the row exists)
                           or --force
  upsert [file|-]          upsert an application record (JSON or TOON on stdin or in a file),
                           guarded like `update`: --expect-stage <stage> or --if-status
                           <12 hex> for a row that exists, --expect-absent for one that
                           does not, --force, --dry
  overview                 stage counts
  queue                    messages waiting for agent:apps (the sync drains them hourly)
  export [file|-]          applications.json from the database (snake_case)
  status                   totals, newest change, queue depth
  query <sql>              read-only SQL over the archive API; psql or ssh only as a fallback
  doctor                   which transports this client has, each probe bounded

The API is $APPFLOW_API (default: delphi's tailnet mount, port 8450).
Writes go to $APPS_WRITE_API (default http://127.0.0.1:8462, the board's
loopback) with 'Authorization: Bearer <appflow-board-bearer>' — $APPS_WRITE_BEARER
when set, read from sops otherwise; they are the only routes that take one.
SQL reaches delphi at $DELPHI_HOST (default: the tailnet FQDN).
Read verbs emit TOON — the record itself is what an agent reads. FORMAT=text
prints a table for a person, FORMAT=json passes JSON through (toon-io.sh is
the shared contract). `upsert` accepts TOON where a JSON record was expected.
EOF
}

case "$verb" in
  list)
    render() {
      jq -r "$stage"'["stage","updated","company","role","status","next","mail"],
        (.[] | [.stage, ((.updatedAt // "")[0:10]), .company, .role, .status,
                (.nextAction // ""), (.linkedMail // 0)]) | @tsv' | rows
    }
    curl -fsS -G "$api/api/applications" --data-urlencode "lim=${LIM:-500}" \
      | toon_emit render
    ;;

  search)
    q=${*:-}
    if [ -z "$q" ]; then usage; exit 2; fi
    # The filter runs before the emit, not inside a text renderer: `toon_emit`
    # with no renderer prints its stdin, so a search that filtered only in the
    # text branch answered every query with the whole table (measured
    # 2026-11-24: 1125 rows for `zzzznomatch`). Filter, then emit what is left.
    #
    # Two resolutions, because this is asked "does this employer already have a
    # row?" and a false `[]` is what mints a duplicate. An employer name carries
    # words the row does not hold — a legal suffix, a city ("CHECK24
    # Vergleichsportal", "Rheinmetall GmbH") — so a word-AND over the whole row
    # answered `[]` for a company that was tracked. Legal, place, industry and
    # role words are struck, and what is left must be the brand: rows whose
    # `company` holds one come back ranked by how many they hold. A query with no
    # brand word left (a role, a status) keeps the whole-row AND.
    render() {
      jq -r "$stage"'["stage","updated","company","role","status","next"],
          (.[] | [.stage, ((.updatedAt // "")[0:10]), .company, .role, .status,
                  (.nextAction // "")]) | @tsv' | rows
    }
    curl -fsS -G "$api/api/applications" --data-urlencode "lim=5000" \
      | jq -c --arg q "$q" '
          ($q | ascii_downcase | gsub("[^a-z0-9]+"; " ") | split(" ")
           | map(select(length >= 2)) | unique) as $all
          | ["gmbh", "mbh", "ag", "se", "kg", "ug", "gbr", "ev", "inc",
             "ltd", "llc", "bv", "nv", "plc", "corp", "sa", "srl", "sas",
             "sarl", "oy", "ab", "aps", "the", "and", "of", "co", "company",
             "group", "holding", "holdings", "international", "germany",
             "deutschland", "austria", "schweiz", "switzerland",
             "software", "solutions", "solution", "systems", "system",
             "technologies", "technology", "tech", "services", "service",
             "consulting", "digital", "data", "cloud", "labs", "media",
             "network", "networks", "security", "global", "it", "ai",
             "engineer", "engineering", "developer", "devops", "sre",
             "platform", "infrastructure", "sysadmin", "administrator",
             "architect", "consultant", "manager", "lead", "senior",
             "junior", "principal", "staff", "kubernetes", "linux", "ops",
             "operations", "reliability", "site", "analyst", "specialist",
             "director", "head", "intern", "working", "student"] as $stop
          | ($all - $stop) as $brand
          | if ($brand | length) > 0 then
              ( [ .[]
                  | (.company // "" | ascii_downcase
                     | gsub("[^a-z0-9]+"; " ")) as $co
                  | [$brand[] as $w | select($co | contains($w))] as $hit
                  | select(($hit | length) > 0)
                  | {row: ., hits: ($hit | length)} ]
                | sort_by([-.hits, .row.updatedAt])
                | map(.row) )
            elif ($all | length) == 0 then []
            else [ .[]
                   | ([.id, .company, .role, .status, (.nextAction // "")]
                      | join(" ") | ascii_downcase) as $hay
                   | select([$all[] as $w | ($hay | contains($w))] | all) ]
            end' \
      | toon_emit render
    ;;

  get)
    id=${1:-}
    if [ -z "$id" ]; then usage; exit 2; fi
    row=$(curl -fsS -G "$api/api/application-get" --data-urlencode "id=$id")
    if [ "$(printf '%s' "$row" | jq 'length')" = "0" ]; then
      echo "apps-db: no application $id" >&2
      exit 1
    fi
    mail=$(curl -fsS -G "$api/api/application-mail" \
      --data-urlencode "applicationId=$id" --data-urlencode "lim=${LIM:-20}")
    render() {
      printf '%s' "$row" | jq -r '.[0] | to_entries[]
        | select(.value != null and .value != "")
        | "\(.key): \(.value)"'
      echo
      echo "mail:"
      printf '%s' "$mail" | jq -r '(.[] | [((.sentAt // "")[0:10]), .tier, .matchedBy, .subject]) | @tsv' | rows
    }
    jq -cn --argjson r "$row" --argjson m "$mail" '{record: $r[0], mail: $m}' \
      | toon_emit render
    ;;

  update)
    id=${1:-}
    if [ -z "$id" ]; then usage; exit 2; fi
    shift
    status=""
    next=""
    role=""
    expect_stage=""
    expect_hash=""
    force=0
    dry=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --status) status=${2:-}; shift 2 ;;
        --next-action) next=${2:-}; shift 2 ;;
        --role) role=${2:-}; shift 2 ;;
        --expect-stage) expect_stage=${2:-}; shift 2 ;;
        --if-status) expect_hash=${2:-}; shift 2 ;;
        --force) force=1; shift ;;
        --dry) dry=1; shift ;;
        *) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
      esac
    done
    if [ -z "$status" ]; then
      echo "apps-db: update needs --status" >&2
      exit 2
    fi
    # A write is a claim about a row you have read. Naming what the row should be
    # now — its stage, or a fingerprint of the status text — is what stops a loop
    # built from the wrong filter from stamping every row it matched: on
    # 2026-11-26 a loop meant for three dead requisitions rewrote 125 live ones,
    # because nothing asked what each row currently said.
    # The runaway guard: more than APPS_DB_WRITE_MAX writes in ten minutes is a
    # loop, not a decision. The log counts across invocations because each write
    # is its own process.
    write_log=${APPS_DB_WRITE_LOG:-$HOME/.local/state/appflow/apps-db-writes.log}
    write_max=${APPS_DB_WRITE_MAX:-50}
    recent=0
    if [ "$force" = 0 ] && [ -r "$write_log" ]; then
      recent=$(awk -v since="$(( $(date +%s) - 600 ))" '$1 >= since' "$write_log" | wc -l | tr -d ' ')
    fi
    if [ "$force" = 0 ] && [ "${recent:-0}" -ge "$write_max" ]; then
      echo "apps-db: refusing update $id — ${recent} writes in ten minutes (ceiling ${write_max}): a loop, not a decision. Re-read the rows, then --force if it really is one." >&2
      exit 5
    fi
    if [ -n "${APPFLOW_ROWS:-}" ] && [ -r "${APPFLOW_ROWS}" ]; then
      current=$(jq -c --arg id "$id" '.[] | select(.id == $id)' "$APPFLOW_ROWS" | head -1)
    else
      current=$(curl -fsS -G "$api/api/application-get" --data-urlencode "id=$id" | jq -c '.[0] // empty')
    fi
    if [ -z "$current" ]; then
      echo "apps-db: no application $id" >&2
      exit 1
    fi
    # The refusal quotes what the row is right now, so nobody has to reconstruct
    # the fingerprint from `get` output — the recipe that got this wrong once.
    if [ "$force" = 0 ] && [ -z "$expect_stage" ] && [ -z "$expect_hash" ]; then
      now_status=$(printf '%s' "$current" | jq -r '.status // ""')
      now_stage=$(printf '%s' "$current" | jq -r '.stage // ""')
      now_hash=$(printf '%s' "$now_status" | sha256sum | cut -c1-12)
      echo "apps-db: refusing update $id — name what the row is now: --expect-stage $now_stage, --if-status $now_hash, or --force" >&2
      exit 2
    fi
    if [ "$force" = 0 ]; then
      row_stage=$(printf '%s' "$current" | jq -r '.stage // ""')
      if [ -n "$expect_stage" ] && [ "$row_stage" != "$expect_stage" ]; then
        echo "apps-db: refusing update $id — the row is in '$row_stage', you asked to write only '$expect_stage'; read it with apps-db get" >&2
        exit 4
      fi
      if [ -n "$expect_hash" ]; then
        # Hash the text a caller gets from `apps-db get`, not jq's trailing
        # newline: the two recipes must agree or every guard looks stale.
        row_status=$(printf '%s' "$current" | jq -r '.status // ""')
        row_hash=$(printf '%s' "$row_status" | sha256sum | cut -c1-12)
        if [ "$row_hash" != "$expect_hash" ]; then
          echo "apps-db: refusing update $id — the status changed since you read it (now $row_hash, you gave $expect_hash)" >&2
          exit 4
        fi
      fi
    fi
    bucket=$(printf '%s' "$status" | jq -Rr "$stage"' stage')
    if [ -z "$next" ]; then
      next=$(printf '%s' "$current" | jq -r '.nextAction // ""')
      if [ "$bucket" = "rejected" ]; then next=none; fi
    fi
    payload=$(jq -cn --arg id "$id" --arg status "$status" --arg stage "$bucket" --arg next "$next" --arg role "$role" \
      '{id: $id, status: $status, stage: $stage, nextAction: $next, role: $role}')
    if [ "$dry" = 1 ]; then
      printf '%s\n' "$payload" | jq .
      exit 0
    fi
    render() { jq -r '.[0] | "\(.id)\t\(.stage)\t\(.status)\t\(.nextAction)"' | rows; }
    response=$(printf '%s' "$payload" | write_post application-update)
    if [ -n "$role" ]; then
      got=$(printf '%s' "$response" | jq -r '.[0].role // empty')
      if [ "$got" != "$role" ]; then
        echo "apps-db: the status write landed but role did not (response carries '${got:-nothing}') — the endpoint predates role support; delphi needs a rebuild past the application-update change" >&2
        exit 3
      fi
    fi
    printf '%s\n' "$response" | toon_emit render
    # Count the write only once the archive accepted it.
    mkdir -p "$(dirname "$write_log")" 2>/dev/null || true
    printf '%s %s\n' "$(date +%s)" "$id" >>"$write_log" 2>/dev/null || true
    ;;

  overview)
    render() {
      jq -r '["stage","applications","with next action"],
          (.[] | [.stage, .applications, .withNextAction]) | @tsv' | rows
    }
    curl -fsS "$api/api/application-pipeline" | toon_emit render
    ;;

  queue)
    render() {
      jq -r '(.[] | [((.sentAt // "")[0:10]), .tier, .sender, .subject]) | @tsv' | rows
    }
    curl -fsS -G "$api/api/agent-queue" \
      --data-urlencode "owner=agent:apps" --data-urlencode "lim=${LIM:-100}" \
      | toon_emit render
    ;;

  export)
    out=${1:-}
    body=$(curl -fsS "$api/api/applications-export" | jq '[.[] | {
      id, company, role, category, language, fit, status,
      next_action: (.nextAction // ""),
      apply_url: (.applyUrl // ""),
      cover_letter_url: (.coverLetterUrl // ""),
      resume_url: (.resumeUrl // ""),
      gmail: (.gmail // ""),
      review_flag: (.reviewFlag // ""),
      notes: (.notes // ""),
      folder_path: (.folderPath // ""),
      message_id: (.messageId // ""),
      recruiter_email: (.recruiterEmail // ""),
      created_at: .createdAt,
      updated_at: .updatedAt
    }]')
    if [ -z "$out" ] || [ "$out" = "-" ]; then
      printf '%s\n' "$body" | toon_emit
    else
      printf '%s\n' "$body" >"$out"
      echo "exported $(printf '%s' "$body" | jq 'length') applications to $out" >&2
    fi
    ;;

  status)
    apps=$(curl -fsS -G "$api/api/applications" --data-urlencode "lim=5000")
    queued=$(curl -fsS -G "$api/api/agent-queue" --data-urlencode "owner=agent:apps" --data-urlencode "lim=500")
    pipeline=$(curl -fsS "$api/api/application-pipeline")
    render() {
      printf 'tracked:        %s\n' "$(printf '%s' "$apps" | jq 'length')"
      printf 'newest change:  %s\n' "$(printf '%s' "$apps" | jq -r 'max_by(.updatedAt).updatedAt // "—"')"
      printf 'linked mail:    %s\n' "$(printf '%s' "$apps" | jq '[.[].linkedMail] | add // 0')"
      printf 'open queue:     %s\n\n' "$(printf '%s' "$queued" | jq 'length')"
      printf '%s' "$pipeline" | jq -r '["stage","applications","with next action"],
          (.[] | [.stage, .applications, .withNextAction]) | @tsv' | rows
    }
    statusdir=$(mktemp -d)
    printf '%s' "$apps" >"$statusdir/apps.json"
    printf '%s' "$queued" >"$statusdir/queue.json"
    printf '%s' "$pipeline" >"$statusdir/pipeline.json"
    jq -cn --slurpfile apps "$statusdir/apps.json" --slurpfile q "$statusdir/queue.json" --slurpfile p "$statusdir/pipeline.json" \
      '{tracked: ($apps[0] | length),
        newestChange: ($apps[0] | max_by(.updatedAt).updatedAt),
        linkedMail: ([$apps[0][].linkedMail] | add // 0),
        openQueue: ($q[0] | length),
        pipeline: $p[0]}' | toon_emit render
    rm -rf "$statusdir"
    ;;

  upsert | add)
    # Both verbs replace a whole record, so the guard below reads one set of
    # variables whichever spelling the caller used.
    upsert_hash=""
    upsert_stage=""
    upsert_absent=0
    upsert_force=0
    upsert_dry=0
    if [ "$verb" = upsert ]; then
      src=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --if-status) upsert_hash=${2:-}; shift 2 ;;
          --expect-stage) upsert_stage=${2:-}; shift 2 ;;
          --expect-absent) upsert_absent=1; shift ;;
          --force) upsert_force=1; shift ;;
          --dry) upsert_dry=1; shift ;;
          -*) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
          *) src=$1; shift ;;
        esac
      done
      if [ -n "$src" ] && [ "$src" != "-" ]; then
        [ -r "$src" ] || { echo "apps-db: cannot read $src" >&2; exit 2; }
        body=$(toon_ingest "$src")
      else
        body=$(toon_ingest)
      fi
      if [ -z "$body" ]; then
        echo "apps-db: upsert needs a JSON or TOON record on stdin or a file" >&2
        exit 2
      fi
    else
      # add — one record from flags, no JSON to write by hand. The id defaults
      # to a slug of company + role, the convention every row in the table
      # already follows; pass --id to reuse an existing one (a re-run with the
      # same id updates in place rather than duplicating).
      company=""; role=""; id=""; apply_url=""; status="lead"; next=""
      notes=""; category=""; language=""; origin="manual"; fit=""; dry=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --id) id=${2:-}; shift 2 ;;
          --company) company=${2:-}; shift 2 ;;
          --role) role=${2:-}; shift 2 ;;
          --apply-url) apply_url=${2:-}; shift 2 ;;
          --status) status=${2:-}; shift 2 ;;
          --next-action) next=${2:-}; shift 2 ;;
          --notes) notes=${2:-}; shift 2 ;;
          --category) category=${2:-}; shift 2 ;;
          --language) language=${2:-}; shift 2 ;;
          --origin) origin=${2:-}; shift 2 ;;
          --fit) fit=${2:-}; shift 2 ;;
          --if-status) upsert_hash=${2:-}; shift 2 ;;
          --expect-stage) upsert_stage=${2:-}; shift 2 ;;
          --expect-absent) upsert_absent=1; shift ;;
          --force) upsert_force=1; shift ;;
          --dry) dry=1; shift ;;
          *) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
        esac
      done
      [ -n "$company" ] && [ -n "$role" ] || {
        echo "apps-db: add needs --company and --role" >&2; exit 2; }
      # The cap is 96 to match the one jobsearch-pipeline computes before it
      # passes --id: at 80 a long lead filed by hand and the same lead filed by
      # the sweep were two rows, so a re-run of `apps:scout` minted the duplicate
      # it was supposed to refuse (HanseMerkur, 2026-12-05).
      if [ -z "$id" ]; then
        id=$(printf '%s %s' "$company" "$role" \
          | tr '[:upper:]' '[:lower:]' \
          | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g; s/-{2,}/-/g' \
          | cut -c1-96)
      fi
      if [ -z "$next" ]; then
        if [ "$(printf '%s' "$status" | jq -Rr "$stage"' stage')" = "rejected" ]; then
          next=none
        else
          next="Review JD and apply"
        fi
      fi
      body=$(jq -cn \
        --arg id "$id" --arg company "$company" --arg role "$role" \
        --arg status "$status" --arg next "$next" --arg applyUrl "$apply_url" \
        --arg notes "$notes" --arg category "$category" --arg language "$language" \
        --arg origin "$origin" --arg fit "$fit" \
        '{id: $id, company: $company, role: $role, status: $status,
          nextAction: $next, applyUrl: $applyUrl, notes: $notes,
          category: $category, language: $language, origin: $origin,
          fit: ($fit | if . == "" then null else tonumber end)}')
      # A stage the caller did not set follows the status, the same rule the
      # hourly sync applies; an explicit --status "lead …" never stages "other".
      body=$(printf '%s' "$body" | jq -c "$stage"'. + {stage: (.status | stage)}')
    fi
    # The route answers 404 for a missing key, so every key is sent and a field
    # the caller omitted becomes null. Both spellings are accepted because the
    # export is snake_case and the API is camelCase, and the caller should not
    # have to remember which side of that line it is on.
    payload=$(printf '%s' "$body" | jq -c "$stage"'
      # `fit` is a 1-5 band in the table (applications_fit_check) while the
      # pipeline scores 0-100 (triage.py FIT_MAP). A raw score used to reach
      # Postgres, violate the CHECK and come back as a 500; band it here so the
      # column and the score agree, and keep the drift in view: FIT_MAP is the
      # other half of this ladder.
      def fitband:
        if . == null or . == "" then null
        elif type == "string" then (tonumber | fitband)
        elif . >= 1 and . <= 5 then floor
        elif . >= 85 then 5
        elif . >= 70 then 4
        elif . >= 55 then 3
        elif . >= 40 then 2
        elif . >= 0 then 1
        else error("apps-db: fit must be a 0-100 score or a 1-5 band") end;
      def f($camel; $snake): (.[$camel] // .[$snake]);
      {
        id: .id,
        company: (.company // "unknown"),
        role: (.role // "unknown"),
        category: (.category // "other"),
        language: (.language // "en"),
        fit: (.fit | fitband),
        status: (.status // ""),
        # An export carries no stage, and "" would land as `other` in the row:
        # a record without one derives it from the status, as the sync does.
        stage: ((.stage // "") as $st | if $st == "" then (.status | stage) else $st end),
        nextAction: f("nextAction"; "next_action"),
        applyUrl: f("applyUrl"; "apply_url"),
        coverLetterUrl: f("coverLetterUrl"; "cover_letter_url"),
        resumeUrl: f("resumeUrl"; "resume_url"),
        gmail: (.gmail // null),
        reviewFlag: f("reviewFlag"; "review_flag"),
        notes: (.notes // null),
        folderPath: f("folderPath"; "folder_path"),
        messageId: f("messageId"; "message_id"),
        recruiterEmail: f("recruiterEmail"; "recruiter_email"),
        createdAt: f("createdAt"; "created_at"),
        updatedAt: f("updatedAt"; "updated_at"),
        origin: (.origin // "manual")
      }') || { echo "apps-db: record is not valid JSON" >&2; exit 2; }
    if [ "$(printf '%s' "$payload" | jq -r '.id // ""')" = "" ]; then
      echo "apps-db: upsert needs an id" >&2
      exit 2
    fi
    # Both verbs replace the whole record, so both get the expectation `update`
    # has — and the same two ways to name it. The status fingerprint was the
    # only guard here, so a caller who had read the row and knew its stage had
    # to hash the status instead, and the one verb that can name a role (`add`)
    # was the one verb that could not say which stage it was overwriting
    # (2026-12-04). `add` keeps its one-lead-at-a-time shape for a new id, but
    # a slug that already exists (a re-run, a collided sweep id) is an
    # overwrite: that is the write behind `add` silently nulling a row's
    # fields, so it is guarded here rather than documented as a known hole.
    rid=$(printf '%s' "$payload" | jq -r '.id')
    curb=""
    if [ -n "${APPFLOW_ROWS:-}" ] && [ -r "${APPFLOW_ROWS}" ]; then
      curb=$(jq -c --arg id "$rid" '.[] | select(.id == $id)' "$APPFLOW_ROWS" | head -1)
    else
      curb=$(curl -fsS -G "$api/api/application-get" --data-urlencode "id=$rid" 2>/dev/null | jq -c '.[0] // empty' || true)
    fi
    write_log=${APPS_DB_WRITE_LOG:-$HOME/.local/state/appflow/apps-db-writes.log}
    write_max=${APPS_DB_WRITE_MAX:-50}
    if [ "$upsert_force" = 0 ]; then
      recent=0
      if [ -r "$write_log" ]; then
        recent=$(awk -v since="$(( $(date +%s) - 600 ))" '$1 >= since' "$write_log" | wc -l | tr -d ' ')
      fi
      if [ "${recent:-0}" -ge "$write_max" ]; then
        echo "apps-db: refusing $verb $rid — ${recent} writes in ten minutes (ceiling ${write_max}): a loop, not a decision." >&2
        exit 5
      fi
      if [ -z "$curb" ]; then
        if [ "$verb" = upsert ] && [ "$upsert_absent" = 0 ]; then
          echo "apps-db: refusing upsert $rid — no such row: pass --expect-absent if this is a new application, or --force" >&2
          exit 2
        fi
      else
        cur_status=$(printf '%s' "$curb" | jq -r '.status // ""')
        cur_hash=$(printf '%s' "$cur_status" | sha256sum | cut -c1-12)
        cur_stage=$(printf '%s' "$curb" | jq -r '.stage // ""')
        if [ "$verb" = add ] && [ "$upsert_absent" = 1 ]; then
          echo "apps-db: refusing add $rid — the row exists (status $cur_hash, stage $cur_stage); drop --expect-absent, or --force to overwrite it" >&2
          exit 2
        fi
        if [ -n "$upsert_stage" ] && [ "$upsert_stage" != "$cur_stage" ]; then
          echo "apps-db: refusing $verb $rid — the row is in '$cur_stage', you asked to write only '$upsert_stage'; read it with apps-db get" >&2
          exit 4
        fi
        if [ -n "$upsert_hash" ]; then
          if [ "$upsert_hash" != "$cur_hash" ]; then
            echo "apps-db: refusing $verb $rid — the status changed since you read it (now $cur_hash, you gave $upsert_hash)" >&2
            exit 4
          fi
        elif [ -z "$upsert_stage" ]; then
          echo "apps-db: refusing $verb $rid — the row exists: pass --expect-stage $cur_stage or --if-status $cur_hash, or --force" >&2
          exit 2
        fi
      fi
    fi
    if [ "${dry:-0}" = "1" ] || [ "${upsert_dry:-0}" = "1" ]; then
      printf '%s\n' "$payload" | jq .
      exit 0
    fi
    render() { jq -r '.[0] | "\(.id)\t\(.company)\t\(.stage)"' | rows; }
    # The response is taken before the render, not piped into it: a refused write
    # leaves an empty body, and the renderer's own "Input is empty" then lands on
    # top of the 403 that caused it — the reason lost, the exit 1 left bare. This
    # is the shape a scout sweep reported as an unexplained exit 1 (2026-12-05).
    response=$(printf '%s' "$payload" | write_post application-upsert) || exit 1
    printf '%s' "$response" | toon_emit render
    mkdir -p "$(dirname "${write_log:-$HOME/.local/state/appflow/apps-db-writes.log}")" 2>/dev/null || true
    printf '%s %s\n' "$(date +%s)" "$(printf '%s' "$payload" | jq -r '.id')" >>"${write_log:-$HOME/.local/state/appflow/apps-db-writes.log}" 2>/dev/null || true
    ;;

  link)
    # Attach one message to the row its mail names — the mirror of `unlink`, for
    # the repair a person reads and no rule re-derives: an acknowledgement that
    # landed on a cluster-scrape row while the named role row holds none.
    # `application-link` upserts, so re-posting a link that already exists only
    # rewrites its class; that is not an attach and would hide the typo, so an
    # existing link is refused. Dry unless --send, because the class is a
    # judgment the caller states (--matched-by/--confidence), not something this
    # verb can derive.
    msg=""
    app=""
    matched="manual"
    conf="1.0"
    send=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --matched-by) matched=${2:-}; shift 2 ;;
        --confidence) conf=${2:-}; shift 2 ;;
        --send) send=1; shift ;;
        --dry) send=0; shift ;;
        --) shift ;;
        -*) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
        *)
          if [ -z "$msg" ]; then msg=$1; elif [ -z "$app" ]; then app=$1; else
            echo "apps-db: too many arguments" >&2; exit 2
          fi
          shift ;;
      esac
    done
    [ "${CONFIRM:-0}" = 1 ] && send=1

    if [ -z "$msg" ] || [ -z "$app" ]; then
      echo "usage: apps-db.sh link <message-id> <application-id> [--matched-by M] [--confidence C] [--send]" >&2
      exit 2
    fi

    links=$(curl -fsS -G "$api/api/message-applications" --data-urlencode "messageId=$msg") || {
      echo "apps-db: the archive did not answer for $msg" >&2; exit 2; }
    mine=$(printf '%s' "$links" | jq -c --arg app "$app" '[.[] | select(.id == $app)]')
    if [ "$(printf '%s' "$mine" | jq 'length')" != "0" ]; then
      echo "apps-db: $msg is already linked to $app — re-posting only rewrites the class, and a class change is apps:relink" >&2
      printf '%s' "$mine" | jq -r '.[0] | "  linked: matched_by=\(.matchedBy // .matched_by) confidence=\(.confidence)"' >&2
      exit 1
    fi
    others=$(printf '%s' "$links" | jq -r --arg app "$app" '.[] | select(.id != $app) | "  stays: \(.id) (\(.stage), \(.company))"')

    if [ "$send" = 0 ]; then
      printf 'dry       would attach %s -> %s\n' "$msg" "$app"
      printf 'link      matched_by=%s confidence=%s\n' "$matched" "$conf"
      if [ -n "$others" ]; then printf '%s\n' "$others"; fi
      echo "          re-run with --send to attach"
      exit 0
    fi

    payload=$(jq -cn --arg m "$msg" --arg a "$app" --arg b "$matched" --arg c "$conf" \
      '{messageId: $m, applicationId: $a, matchedBy: $b, confidence: ($c | tonumber)}')
    got=$(printf '%s' "$payload" | write_post application-link) || {
      echo "apps-db: the write front refused the link — check APPS_WRITE_API and APPS_WRITE_BEARER" >&2
      exit 1
    }
    if [ "$(printf '%s' "$got" | jq 'length' 2>/dev/null || echo 0)" = "0" ]; then
      echo "apps-db: the link returned no row" >&2
      exit 1
    fi
    printf 'attached  %s -> %s\n' "$msg" "$app"
    # The write routes answer camelCase (`matchedBy`); the snake_case fallback
    # covers a client talking to a build that has not caught up. confidence
    # rides the payload only — application-link's returning clause omits it.
    printf '%s' "$got" | jq -r '.[0] | "link      matched_by=\(.matchedBy // .matched_by)\(if .confidence then " confidence=\(.confidence)" else "" end)"'
    if [ -n "$others" ]; then printf '%s\n' "$others"; fi
    ;;

  unlink)
    # Sever one message from one application. Two modes:
    #   unlink --report                  the twin rows: one mail linked to two
    #                                    applications that are both still moving
    #   unlink <message-id> <app-id> [--send]
    #                                    dry by default — prints what would be
    #                                    cut; --send posts the deletion
    # The link table's philosophy is that a changed mind writes a fresher link,
    # but a second link cannot fix one mail attributed to two live rows: the
    # wrong twin keeps absorbing the thread, which is the tracker hygiene
    # failure this verb exists to close. The cut itself is irreversible from
    # the archive's point of view, so the dry output is the review.
    msg=""
    app=""
    send=0
    report=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --report) report=1; shift ;;
        --send) send=1; shift ;;
        --dry) send=0; shift ;;
        --) shift ;;
        -*) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
        *)
          if [ -z "$msg" ]; then msg=$1; elif [ -z "$app" ]; then app=$1; else
            echo "apps-db: too many arguments" >&2; exit 2
          fi
          shift ;;
      esac
    done
    [ "${CONFIRM:-0}" = 1 ] && send=1

    if [ "$report" = 1 ]; then
      sql="select am.message_id, a.id, a.company, a.role, a.stage, am.matched_by, am.confidence
        from application_mail am
        join applications a on a.id = am.application_id
        where am.message_id in (
          select am2.message_id from application_mail am2
          join applications a2 on a2.id = am2.application_id
          where a2.stage not in ('rejected', 'duplicate')
          group by am2.message_id having count(distinct a2.id) > 1
        )
        order by am.message_id, a.id"
      out=$(curl -fsS -m 20 -X POST -H 'content-type: application/json' \
        -d "$(jq -cn --arg q "$sql" '{q: $q}')" "$api/api/pipeline-sql") || {
        echo "apps-db: the archive did not answer the twin query" >&2; exit 2; }
      n=$(printf '%s' "$out" | jq '[.[].message_id] | unique | length')
      if [ "$n" = 0 ]; then
        echo "no twin rows: every message answers to at most one moving row"
      else
        echo "$n message(s) answer to more than one moving row:"
        printf '%s' "$out" | jq -r '.[] | [.message_id, .id, .stage, .matched_by, (.confidence|tostring), .company] | @tsv' | rows
        echo
        echo "cut the wrong link: task apps:unlink -- <message-id> <application-id> [--send]"
      fi
      exit 0
    fi

    if [ -z "$msg" ] || [ -z "$app" ]; then
      echo "usage: apps-db.sh unlink --report | unlink <message-id> <application-id> [--send]" >&2
      exit 2
    fi

    links=$(curl -fsS -G "$api/api/message-applications" --data-urlencode "messageId=$msg") || {
      echo "apps-db: the archive did not answer for $msg" >&2; exit 2; }
    mine=$(printf '%s' "$links" | jq -c --arg app "$app" '[.[] | select(.id == $app)]')
    if [ "$(printf '%s' "$mine" | jq 'length')" = "0" ]; then
      echo "apps-db: no link from $msg to $app — cutting nothing is a typo, not a noop" >&2
      printf '%s' "$links" | jq -r '.[] | "  linked: \(.id) (\(.stage))"' >&2
      exit 1
    fi
    others=$(printf '%s' "$links" | jq -r --arg app "$app" '.[] | select(.id != $app) | "  stays: \(.id) (\(.stage), \(.company))"')

    if [ "$send" = 0 ]; then
      printf 'dry       would cut %s -> %s\n' "$msg" "$app"
      printf '%s' "$mine" | jq -r '.[0] | "link      matched_by=\(.matchedBy // .matched_by) confidence=\(.confidence)"'
      [ -n "$others" ] && printf '%s\n' "$others"
      echo "          re-run with --send to cut"
      exit 0
    fi

    payload=$(jq -cn --arg m "$msg" --arg a "$app" '{messageId: $m, applicationId: $a}')
    cut=$(printf '%s' "$payload" | write_post application-unlink) || {
      echo "apps-db: the write front refused the unlink — check APPS_WRITE_API and APPS_WRITE_BEARER" >&2
      exit 1
    }
    if [ "$(printf '%s' "$cut" | jq 'length' 2>/dev/null || echo 0)" = "0" ]; then
      echo "apps-db: the unlink returned no row — the link was already gone" >&2
      exit 1
    fi
    printf 'cut       %s -> %s\n' "$msg" "$app"
    printf '%s' "$cut" | jq -r '.[0] | "severed   matched_by=\(.matchedBy // .matched_by) confidence=\(.confidence)"'
    ;;

  archive)
    # A discovered row is a claim about an application the pipeline never made:
    # the mail named an employer and nothing ever named a requisition. It sits
    # at an active stage with the `undiscovered` placeholder role — the UNNAMED
    # shape `task checks:appflow` refuses — and the only evidence behind it is
    # mail.
    #
    # Mail proof is the whole guard. A row with a link has the message that
    # named it, so the row was not invented. A row with no link has nothing
    # this verb can name, so it is reported and left for a person: inventing a
    # role, or a rejection, out of silence is the one write that would make the
    # tracker lie. The rows are read fresh, and the write itself is this
    # script's `update`, which re-reads the row and enforces the ceiling.
    id=""
    send=0
    lim=${LIM:-5000}
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --send) send=1; shift ;;
        --dry) send=0; shift ;;
        --lim) lim=${2:-}; shift 2 ;;
        -*) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
        *) id=${1:-}; shift ;;
      esac
    done
    [ "${CONFIRM:-0}" = 1 ] && send=1
    if [ -n "${APPFLOW_ROWS:-}" ] && [ -r "${APPFLOW_ROWS}" ]; then
      archive_rows=$(cat "$APPFLOW_ROWS")
    else
      archive_rows=$(curl -fsS -G "$api/api/applications" --data-urlencode "lim=$lim") || {
        echo "apps-db: the archive did not answer the row list" >&2
        exit 2
      }
    fi
    today=$(date +%F)
    phantom=0
    proven=0
    unproven=0
    while IFS=$'\t' read -r rid rstage rmail; do
      [ -n "$rid" ] || continue
      phantom=$((phantom + 1))
      if [ "${rmail:-0}" -le 0 ]; then
        unproven=$((unproven + 1))
        printf 'UNPROVEN  %s — stage=%s, no linked mail: name the role instead\n' \
          "$rid" "$rstage"
        continue
      fi
      proven=$((proven + 1))
      if [ "$send" = 0 ]; then
        printf 'would     %s — stage %s -> other, %s mail link(s)\n' \
          "$rid" "$rstage" "$rmail"
        continue
      fi
      set +e
      "${BASH_SOURCE[0]}" update "$rid" \
        --status "Archived $today — the mail named the employer, no requisition named" \
        --next-action none --expect-stage "$rstage"
      urc=$?
      set -e
      case "$urc" in
        0) ;;
        4) echo "changed   $rid — the row moved since it was read; re-run archive" >&2 ;;
        *) exit "$urc" ;;
      esac
    done < <(printf '%s' "$archive_rows" | jq -r --arg id "$id" '
      def active: ((.stage // "") as $st
        | any(["prep","applied","screening","interview","manual","contacted"][]; . == $st));
      def placeholder: (((.role // "") | ascii_downcase)
        | (. == "undiscovered" or . == "unknown" or . == ""));
      .[] | select(active and placeholder) | select($id == "" or .id == $id)
      | [.id, (.stage // ""), ((.linkedMail // 0) | tostring)] | @tsv')
    if [ "$phantom" = 0 ]; then
      echo "no phantom-applied rows: every active row names a role"
      exit 0
    fi
    printf 'phantom   %s row(s): %s with mail proof, %s without\n' \
      "$phantom" "$proven" "$unproven"
    if [ "$send" = 0 ]; then
      echo "          re-run with --send to archive the rows with mail proof"
    fi
    [ "$unproven" = 0 ] || exit 1
    ;;

  dedupe)
    # An identical requisition discovered twice is one row's worth of work and
    # two rows' worth of noise: the hygiene check refuses the pair until one row
    # says it is not the row to work (`duplicate of …`). The election is
    # evidence, not taste — mail is the only fact a row cannot invent — so a
    # single mailed row wins its group, and a group where nothing distinguishes
    # the rows is a decision this verb refuses to make for you: --keep names it.
    #
    # Two refusals keep the stamp honest. A row holding more mail than the
    # survivor is never stamped, because the links would have to move first
    # (apps:link/apps:unlink) and a status stamp cannot outrank mail. And the
    # plan is all-or-nothing: one undecided group writes nothing, since a partial
    # pass leaves the gate red and the operator re-running anyway.
    send=0
    lim=${LIM:-5000}
    keeps=()
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --send) send=1; shift ;;
        --dry) send=0; shift ;;
        --keep) keeps+=("${2:-}"); shift 2 ;;
        --lim) lim=${2:-}; shift 2 ;;
        -*) echo "apps-db: unknown flag $1" >&2; exit 2 ;;
        *) echo "apps-db: dedupe takes no positional argument ('$1') — --keep <id> elects a survivor" >&2; exit 2 ;;
      esac
    done
    [ "${CONFIRM:-0}" = 1 ] && send=1

    if [ -n "${APPFLOW_ROWS:-}" ] && [ -r "${APPFLOW_ROWS}" ]; then
      dedupe_rows=$(cat "$APPFLOW_ROWS")
    else
      dedupe_rows=$(curl -fsS -G "$api/api/applications" --data-urlencode "lim=$lim") || {
        echo "apps-db: the archive did not answer the row list" >&2
        exit 2
      }
    fi
    field() {
      printf '%s' "$dedupe_rows" | jq -r --arg id "$1" --arg f "$2" '.[] | select(.id == $id) | .[$f] // ""'
    }
    # The group rule is the check's own — same (company, role), more than one row,
    # none declared — so this verb sees exactly the pairs `task checks:appflow`
    # refuses and nothing else. Declared rows are dropped from the group rather
    # than dropping the group: one stamp used to hide every later duplicate of
    # the same requisition.
    groups=$(printf '%s' "$dedupe_rows" | jq -r '
      def declared: ((.status // "") | test("duplicate|merged into"; "i"));
      group_by([.company, .role])[]
      | [.[] | select(declared | not)]
      | select(length > 1)
      | [.[0].company, .[0].role, ([.[] | .id] | join(","))] | @tsv')
    if [ -z "$groups" ]; then
      echo "no duplicate pairs: every (company, role) names one row"
      exit 0
    fi

    pairs=0; undecided=0; refused=0
    plan=(); used_keeps=()
    while IFS=$'\t' read -r company role ids; do
      [ -n "$ids" ] || continue
      pairs=$((pairs + 1))
      IFS=, read -ra members <<<"$ids"
      survivor=""
      for k in ${keeps[@]+"${keeps[@]}"}; do
        for m in "${members[@]}"; do
          [ "$k" = "$m" ] && survivor=$k
        done
        # A pair whose roles differ only by spacing still hides the employer's
        # real row outside the group (virtual7 split three ways), so a keep from
        # the same employer is honoured rather than refused as off-pair.
        if [ -z "$survivor" ]; then
          mine=$(printf '%s' "$dedupe_rows" | jq -r --arg id "$k" '.[] | select(.id == $id) | ((.company // "") | ascii_downcase)')
          here=$(printf '%s' "$dedupe_rows" | jq -r --arg id "${members[0]}" '.[] | select(.id == $id) | ((.company // "") | ascii_downcase)')
          if [ -n "$mine" ] && [ "$mine" = "$here" ]; then survivor=$k; fi
        fi
        if [ -n "$survivor" ]; then used_keeps+=("$k"); break; fi
      done
      mailed=()
      for m in "${members[@]}"; do
        n=$(field "$m" linkedMail); [ "${n:-0}" -gt 0 ] && mailed+=("$m")
      done
      if [ -z "$survivor" ] && [ "${#mailed[@]}" = 1 ]; then survivor=${mailed[0]}; fi
      if [ -z "$survivor" ]; then
        undecided=$((undecided + 1))
        printf 'DECIDE    %s · %s\n' "$company" "$role"
        for m in "${members[@]}"; do
          printf '          %s (%s, %s mail)\n' "$m" "$(field "$m" stage)" "$(field "$m" linkedMail)"
        done
        printf '          no mail separates them: --keep <id> names the survivor\n'
        continue
      fi
      printf 'pair      %s · %s\n' "$company" "$role"
      printf 'keep      %s (%s, %s mail)\n' "$survivor" "$(field "$survivor" stage)" "$(field "$survivor" linkedMail)"
      for m in "${members[@]}"; do
        [ "$m" = "$survivor" ] && continue
        mine=$(field "$m" linkedMail); theirs=$(field "$survivor" linkedMail)
        if [ "${mine:-0}" -gt "${theirs:-0}" ]; then
          refused=$((refused + 1))
          printf 'REFUSE    %s holds %s mail against the survivor %s: move the link first (apps:link / apps:unlink)\n' \
            "$m" "$mine" "$theirs"
          continue
        fi
        plan+=("$m"$'\t'"$survivor"$'\t'"$(field "$m" status)"$'\t'"$(field "$m" stage)")
        printf 'would     stamp %s duplicate of %s — %s mail, stage %s\n' \
          "$m" "$survivor" "${mine:-0}" "$(field "$m" stage)"
      done
    done <<<"$groups"

    for k in ${keeps[@]+"${keeps[@]}"}; do
      found=0
      for u in ${used_keeps[@]+"${used_keeps[@]}"}; do [ "$u" = "$k" ] && found=1; done
      if [ "$found" = 0 ]; then
        echo "apps-db: --keep $k names no row in any duplicate pair — refused as a typo" >&2
        exit 2
      fi
    done

    if [ "$undecided" -gt 0 ] || [ "$refused" -gt 0 ]; then
      printf 'summary   %s pair(s): %s undecided group(s), %s refused stamp(s) — nothing written\n' \
        "$pairs" "$undecided" "$refused"
      echo "          name a survivor with --keep <id> (or move the mail), then re-run"
      exit 1
    fi
    printf 'summary   %s pair(s), %s row(s) to stamp\n' "$pairs" "${#plan[@]}"
    if [ "$send" = 0 ]; then
      echo "          re-run with --send to stamp the duplicates"
      exit 0
    fi

    wrote=0
    for entry in "${plan[@]}"; do
      IFS=$'\t' read -r dup keep status stage <<<"$entry"
      new="duplicate of $keep — $status"
      # The write goes through `update`, so it re-reads the row and re-enforces
      # the ceiling; the fingerprint is the status this plan was built from, so a
      # row that changed under the plan is refused rather than overwritten.
      hash=$(printf '%s' "$status" | sha256sum | cut -c1-12)
      set +e
      "${BASH_SOURCE[0]}" update "$dup" --status "$new" --next-action none \
        --expect-stage "$stage" --if-status "$hash" >/dev/null
      urc=$?
      set -e
      case "$urc" in
        0) wrote=$((wrote + 1)); printf 'stamped   %s -> duplicate of %s\n' "$dup" "$keep" ;;
        4) echo "changed   $dup — the row moved since it was read; re-run dedupe" >&2 ;;
        *) exit "$urc" ;;
      esac
    done
    printf '%s row(s) stamped\n' "$wrote"
    ;;

  query)
    sql=${*:-}
    if [ -z "$sql" ]; then usage; exit 2; fi
    # The read-only route is the transport every tailnet client has: it replaced
    # the ssh hop that stalled on a Tailscale auth check. A 404 means the archive
    # predates the route and 000 means it is unreachable, and only those two fall
    # through to SQL proper; a refusal from the route is the answer, not a retry.
    out=$(mktemp)
    trap 'rm -f "$out"' EXIT
    code=$(curl -sS -m 20 -o "$out" -w '%{http_code}' -X POST \
      -H 'content-type: application/json' \
      -d "$(jq -cn --arg q "$sql" '{q: $q}')" \
      "$api/api/pipeline-sql" 2>/dev/null || echo 000)
    case "$code" in
      2*)
        jq -r 'if length == 0 then empty
               else (.[0] | keys_unsorted | @tsv), (.[] | [.[]] | @tsv) end' "$out"
        exit 0
        ;;
      404 | 000) : ;;
      *)
        echo "apps-db: the archive refused the statement" >&2
        cat "$out" >&2
        exit 1
        ;;
    esac
    if pg_local; then
      exec psql -d email_archive -Atc "$sql"
    fi
    # SQL is the one verb the API does not expose, so it is the only one that may
    # need delphi itself. Probe before spending the caller's time: a client
    # without the role used to wait four minutes on an auth prompt.
    if ! ssh_ok; then
      echo "apps-db: no SQL transport on this host" >&2
      echo "apps-db: the archive role lives on delphi and ssh to $delphi_host is not answering" >&2
      echo "apps-db: pipeline verbs still work over the API — task apps:doctor says which" >&2
      exit 3
    fi
    # The pipe keeps the SQL out of the remote shell's quoting.
    printf '%s\n' "$sql" | ssh "${ssh_opts[@]}" "$delphi_host" \
      "sudo -u postgres psql -d email_archive -At"
    ;;

  doctor)
    # One call answers what this client can do, so nobody discovers a missing
    # transport by waiting for a timeout.
    if body=$(curl -fsS -m 6 "$api/api/application-pipeline" 2>&1); then
      printf 'api       reachable (%s stage(s)) — list, search, get, update, upsert, export\n' \
        "$(printf '%s' "$body" | jq 'length' 2>/dev/null || echo '?')"
    else
      printf 'api       UNREACHABLE — %s\n' "$(printf '%s' "$body" | head -1)"
    fi
    if curl -fsS -m 6 -X POST -H 'content-type: application/json' \
      -d '{"q":"select 1"}' "$api/api/pipeline-sql" >/dev/null 2>&1; then
      printf 'sql       over the API (/api/pipeline-sql) — apps:query runs anywhere\n'
    elif pg_local; then
      printf 'sql       local role answers — apps:query runs here\n'
    elif ssh_ok; then
      printf 'sql       over ssh to %s — apps:query runs here\n' "$delphi_host"
    else
      printf 'sql       absent — role is on delphi, ssh not answering; apps:query exits 3\n'
    fi
    if [ -d "${APPS_DIR:-/srv/data/projects/antigravity-application-workflow}" ]; then
      printf 'typst     checkout mounted — build, audit, followups\n'
    elif ssh -n -o BatchMode=yes -o ConnectTimeout=5 "${APPS_HOST:-frieren}" true 2>/dev/null; then
      printf 'typst     no checkout here — build, audit, followups delegate to %s over ssh\n' "${APPS_HOST:-frieren}"
    else
      printf 'typst     absent — no checkout and %s not answering; build, audit, followups exit 127\n' "${APPS_HOST:-frieren}"
    fi
    if [ -f "${PII_FILE:-$HOME/.config/appflow/pii.json}" ]; then
      printf 'pii       %s\n' "${PII_FILE:-$HOME/.config/appflow/pii.json}"
    else
      printf 'pii       absent — run task apps:pii:sync on this host\n'
    fi
    ;;

  help | -h | --help)
    usage
    ;;

  *)
    echo "apps-db: unknown verb $verb" >&2
    usage
    exit 2
    ;;
esac
