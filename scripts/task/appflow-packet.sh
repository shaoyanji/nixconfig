#!/usr/bin/env bash
# shellcheck shell=bash
# Build an application packet with Nix: the artifact is a store path.
#
# One base file — the public resume.json / lebenslauf.json gist (cache-backed;
# a local JSON Resume is the offline fallback) — plus the application record from
# the hub's API. `nix build` evaluates modules/plugins/appflow/packet.nix, so
# typst runs in the sandbox and nothing is written into a state directory.
#
# The base file is a corpus, not a page. When a job description is supplied the
# packet is built from its projection onto that description: `--jd FILE`, or
# `$CONFIG/jd/<id>.txt` when the file exists, which is where a description goes
# for the application it belongs to. With neither, the CV is the whole corpus, as
# before.
#
# Usage:
#   appflow-packet.sh --id <application> [--resume P] [--letter P] [--jd P]
#                     [--language de|en] [--pages N] [--out <link>]
#                     [--max-highlights N] [--max-projects N]
set -euo pipefail

API="${EMAIL_ARCHIVE_API:-https://delphi.cloudforest-kardashev.ts.net:8450}"
CONFIG="${APPFLOW_CONFIG:-$HOME/.config/appflow}"
# Packets are private job material: they live with the appflow data, not in
# the repo and not under the mail hub's state, so one path answers "where
# is that application's CV"
PACKETS="${APPFLOW_PACKETS:-${XDG_STATE_HOME:-$HOME/.local/state}/appflow/submissions}"
REPO="$(git rev-parse --show-toplevel)"

id=""
out=""
resume=""
letter=""
pages=""
language=""
max_highlights=""
max_projects=""
example=0
repair=0

usage() { sed -n '4,12p' "$0" | sed 's/^# \{0,1\}//'; }

jd=""
while [ $# -gt 0 ]; do
  case "$1" in
    --id) id="${2:-}"; shift 2 ;;
    --resume) resume="${2:-}"; shift 2 ;;
    --letter) letter="${2:-}"; shift 2 ;;
    --jd) jd="${2:-}"; shift 2 ;;
    --pages) pages="${2:-}"; shift 2 ;;
    --max-highlights) max_highlights="${2:-}"; shift 2 ;;
    --max-projects) max_projects="${2:-}"; shift 2 ;;
    --language) language="${2:-}"; shift 2 ;;
    --out) out="${2:-}"; shift 2 ;;
    --example) example=1; shift ;;
    --repair) repair=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "appflow-packet: unknown argument $1" >&2; exit 2 ;;
  esac
done

# Rows built before the copy change are still links. `--repair` materializes every
# link that still resolves and names every one that does not, so a store that was
# collected once cannot hide behind a link nobody checked. Files landed by hand
# in a row (a PR draft, a note) are left alone: only links are touched.
repair_packets() {
  local dir src tmp dead=0 moved=0 tightened=0
  # The glob matters: `for d in */` never yields a broken symlink, which is what a
  # first survey counted as "no dangling rows" on 2026-11-26 while 139 rows were
  # dead. Every entry is visited, link or not.
  for dir in "$PACKETS"/*; do
    [ -e "$dir" ] || [ -L "$dir" ] || continue
    if [ ! -L "$dir" ] && [ -d "$dir" ]; then
      # A row that is already a copy can still be world-readable: tighten it.
      chmod 700 "$dir" 2>/dev/null || true
      chmod 600 "$dir"/*.pdf "$dir"/*.json "$dir"/*.md 2>/dev/null || true
      tightened=$((tightened + 1))
      continue
    fi
    src=$(readlink -f "$dir" 2>/dev/null) || src=""
    if [ -n "$src" ] && [ -r "$src/anschreiben.pdf" ] && [ -r "$src/lebenslauf.pdf" ]; then
      tmp="$dir.materialize.$$"
      if mkdir -p "$tmp" && cp -a "$src"/. "$tmp"/; then
        chmod 700 "$tmp" 2>/dev/null || true
        chmod 600 "$tmp"/* 2>/dev/null || true
        rm -f "$dir" && mv "$tmp" "$dir"
        moved=$((moved + 1))
        echo "materialized $dir"
      else
        rm -rf "$tmp"
        echo "unreadable   $dir -> $src" >&2
        dead=$((dead + 1))
      fi
    else
      echo "dangling     $dir -> $(readlink "$dir")" >&2
      dead=$((dead + 1))
    fi
  done
  printf 'repair    %s materialized, %s tightened, %s dangling\n' "$moved" "$tightened" "$dead"
  [ "$dead" -eq 0 ]
}

if [ "$repair" = 1 ]; then
  mkdir -p "$PACKETS"
  repair_packets
  exit $?
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Today's date is an input, not a clock read: the build runs with
# SOURCE_DATE_EPOCH=1980-01-01, so `datetime.today()` inside typst is not today.
today="$(date +%F)"
name="application"
if [ -n "$id" ]; then
  command -v curl >/dev/null || { echo "appflow-packet: curl is required" >&2; exit 2; }
  # The record supplies the diff and the language; a JSON Resume in `en` renders
  # English headings, anything else German (the resume's own "german").
  curl -fsS --max-time 20 "$API/api/application-get?id=$(jq -rn --arg v "$id" '$v|@uri')" \
    >"$work/row.json"
  # A dropped row is not an application, so a packet for one is a stale artifact
  # by definition. The ionq row was dropped at lead review on 2026-11-24 and kept
  # a letter written for another employer, and nothing refused to rebuild it. The
  # status is the row's own word, so a drop refuses the build before it spends one.
  row_status="$(jq -r '(.[0] // {}).status // ""' "$work/row.json")"
  case "$row_status" in
    Dropped* | dropped*)
      echo "appflow-packet: $id is dropped — no packet is built for it" >&2
      echo "  status: $row_status" >&2
      echo "  a dropped row is not an application: quarantine its packet, or revive the row." >&2
      exit 1
      ;;
  esac
  jq --arg v "$id" '
        (.[0] // error("no application " + $v))
        | {
            id,
            company,
            role,
            apply_url: (.applyUrl // ""),
            language: (if (.language // "") == "en" or (.language // "") == "english_us"
                       then "en" else "de" end),
                        pages: (.pages // (if (.category // "") == "minijob" or (.category // "") == "hospitality"
                       then 1 else 2 end))
          }' "$work/row.json" | jq --arg d "$today" '. + {date: $d}' >"$work/application.json"
  name="$id"
else
  if [ "$example" = 1 ]; then
    jq -n --arg d "$today" \
      '{company: "Beispiel GmbH", role: "Platform Engineer", apply_url: "", language: "de", date: $d}' \
      >"$work/application.json"
    name="example"
  else
    jq -n --arg d "$today" '{language: "de", date: $d}' >"$work/application.json"
  fi
fi

# A record's language is the packet's own, but a row filed as `en` can still be a
# German application: --language overrides headings and corpus choice without
# editing the database, which is the only lever when the API refuses the field.
if [ -n "$language" ]; then
  jq --arg l "$language" '.language = $l' "$work/application.json" >"$work/application.lang.json"
  mv "$work/application.lang.json" "$work/application.json"
fi

# The fixture is committed and fictional, so the build is testable on any host
# with no private data and no database: `task agents:apps:packet EXAMPLE=1`.
if [ "$example" = 1 ]; then
  resume="${resume:-$REPO/modules/plugins/appflow/templates/example/resume.json}"
  letter="${letter:-$REPO/modules/plugins/appflow/templates/example/letter.json}"
fi

# A description kept next to the application's other material: `-` reads stdin,
# so a scraped ad never has to be pasted into a file by hand. Without a local
# file the stored `jd` document in the database is the reference text.
if [ -z "$jd" ] && [ -n "$id" ]; then
  if [ -f "$CONFIG/jd/$id.txt" ]; then
    jd="$CONFIG/jd/$id.txt"
  else
    db_jd=$(curl -fsS --max-time 20 "$API/api/application-document?applicationId=$(jq -rn --arg v "$id" '$v|@uri')" 2>/dev/null \
      | jq -j '[.[] | select(.kind == "jd") | .body][0] // empty' 2>/dev/null || true)
    if [ -n "$db_jd" ]; then
      printf '%s' "$db_jd" >"$work/jd-db.txt"
      jd="$work/jd-db.txt"
    fi
  fi
fi
jd_clause=""
if [ -n "$jd" ]; then
  if [ "$jd" = "-" ]; then
    cat >"$work/jd.txt"
  else
    [ -s "$jd" ] || { echo "appflow-packet: $jd is empty or missing" >&2; exit 2; }
    cp "$jd" "$work/jd.txt"
  fi
  [ -s "$work/jd.txt" ] || { echo "appflow-packet: no job description on stdin" >&2; exit 2; }
  jd_clause="jd = $work/jd.txt;"
fi

# A German application is built from the German corpus, not from German headings
# over English prose. The corpus comes from the public gist (fresh when gh can
# reach it, else the cache); a local file is only the offline fallback. The
# fictional example stays on its own file, and an explicit --resume always wins.
lang="$(jq -r '.language // "de"' "$work/application.json")"
if [ -n "$resume" ]; then
  resume_src="$resume"
else
  if [ "$lang" = "de" ]; then corpus_leaf=lebenslauf; else corpus_leaf=resume; fi
  gist_src=$(bash "$REPO/scripts/task/matt-gist.sh" gist-path "$corpus_leaf" 2>/dev/null || true)
  if [ -n "$gist_src" ] && [ -s "$gist_src" ]; then
    resume_src="$gist_src"
  elif [ "$example" = 1 ]; then
    resume_src="$REPO/modules/plugins/appflow/templates/example/resume.json"
  elif [ "$lang" = "de" ] && [ -f "$CONFIG/lebenslauf.json" ]; then
    resume_src="$CONFIG/lebenslauf.json"
  else
    resume_src="$CONFIG/resume.json"
    if [ "$lang" = "de" ] && [ ! -f "$CONFIG/lebenslauf.json" ]; then
      echo "appflow-packet: German application with no German gist or $CONFIG/lebenslauf.json" >&2
      echo "  the CV would carry German headings over English prose; run task matt:gist:pull." >&2
    fi
  fi
fi
if [ ! -f "$resume_src" ]; then
  echo "appflow-packet: no resume.json at $resume_src" >&2
  echo "  the gists were unreachable and no local JSON Resume exists; run task matt:gist:pull." >&2
  exit 2
fi
cp "$resume_src" "$work/resume.json"

# The packet is the document that carries what no page does: a phone number and a
# street address. They are decrypted here, at build time, from
# modules/secrets/pii.yaml — the corpus never holds them, and the fictional
# example never borrows them.
pii_json="$CONFIG/pii.json"
if [ "$example" != 1 ] && [ ! -s "$pii_json" ] && [ -x "$REPO/scripts/task/pii.sh" ]; then
  APPFLOW_PII="$pii_json" "$REPO/scripts/task/pii.sh" sync >/dev/null 2>&1 || true
fi
if [ "$example" != 1 ] && [ -s "$pii_json" ]; then
  jq --slurpfile pii "$pii_json" '.basics = ((.basics // {}) * ($pii[0].basics // {}))' \
    "$work/resume.json" >"$work/resume.private.json"
  mv "$work/resume.private.json" "$work/resume.json"
elif [ "$example" != 1 ]; then
  echo "appflow-packet: no $pii_json — the CV carries no phone or street address" >&2
fi

letter_clause=""
letter_src="${letter:-}"
# A tailored letter sits with the application's other material (`letters/<id>.json`,
# and there are 266 of them), so that file is the default rather than the one
# generic `letter.json`. A row with no tailored letter is a hard failure: the
# generic fallback built a packet `appflow-send` refused as incomplete, and the
# row had to be rebuilt by hand afterwards (2026-12-04). The generic file is
# still the default for a build with no `--id`, which is a corpus probe.
if [ -z "$letter_src" ] && [ -n "$id" ]; then
  letter_src="$CONFIG/letters/$id.json"
fi
letter_src="${letter_src:-$CONFIG/letter.json}"
if [ -f "$letter_src" ]; then
  cp "$letter_src" "$work/letter.json"
  letter_clause="letter = $work/letter.json;"
elif [ -n "$id" ] && [ -z "$letter" ]; then
  echo "appflow-packet: $id has no tailored letter — refusing a CV-only packet" >&2
  echo "  looked for $CONFIG/letters/$id.json" >&2
  echo "  write it (task apps:lane STAGE=tailor ID=$id), or pass --letter <file>." >&2
  exit 3
elif [ -n "$letter" ]; then
  echo "appflow-packet: no letter at $letter" >&2
  echo "  --letter names a file that is not there; nothing to build the packet with." >&2
  exit 2
else
  echo "appflow-packet: no letter.json — building the CV only" >&2
fi

pages_clause=""
pages="${pages:-$(jq -r '.pages // empty' "$work/application.json" 2>/dev/null || true)}"
if [ -n "$pages" ]; then
  pages_clause="pages = $pages;"
fi

# Selection caps for one row: a shorter projection is the only lever when the
# derived CV spills past the page budget (reverion, 2026-12-27). Unset keeps
# mkPacket's defaults (4 highlights, 4 projects).
select_parts=()
for cap in max_highlights max_projects; do
  value="${!cap}"
  if [ -n "$value" ]; then
    case "$value" in
      *[!0-9]*) echo "appflow-packet: --${cap//_/-} needs a whole number, got $value" >&2; exit 2 ;;
    esac
  fi
done
[ -n "$max_highlights" ] && select_parts+=("maxHighlights = $max_highlights;")
[ -n "$max_projects" ] && select_parts+=("maxProjects = $max_projects;")
select_clause=""
if [ ${#select_parts[@]} -gt 0 ]; then
  select_clause="select = { ${select_parts[*]} };"
fi

expr="let
  repo = $REPO;
  flake = builtins.getFlake (\"path:\" + toString repo);
  pkgs = flake.inputs.nixpkgs.legacyPackages.\${builtins.currentSystem};
in
  (import (repo + \"/modules/plugins/appflow/packet.nix\") { inherit pkgs; }).mkPacket {
    application = $work/application.json;
    resume = $work/resume.json;
    $letter_clause
    $jd_clause
    $pages_clause
    $select_clause
    name = \"$name\";
  }"

store_path="$(nix build --option max-jobs 4 --option builders "" --impure --no-link --print-out-paths --expr "$expr")"
echo "artifact  $store_path"
ls -1 "$store_path"

# The projection is part of the packet, not a side effect: which lines were kept
# is the one thing a reviewer needs to check before sending it.
if [ -n "$jd" ] && [ -f "$store_path/selection.json" ]; then
  printf 'selected  '
  jq -r '. as $a
    | ([$a.work[].kept] | add) as $h
    | ([$a.work[].of] | add) as $ho
    | ($a.projects.kept | length) as $p
    | ($p + ($a.projects.dropped | length)) as $po
    | "\($h)/\($ho) highlights, \($p)/\($po) projects"' \
    "$store_path/selection.json"
  echo "audit     $store_path/selection.json"
fi

target="${out:-$PACKETS/$name}"
mkdir -p "$(dirname "$target")"
# A packet is private: it carries the phone number and street address decrypted
# at build time. The repo is public, so an --out pointing into it is refused
# rather than written and later committed under force (2026-11-22).
case "$(readlink -f "$(dirname "$target")" 2>/dev/null)/" in
"$REPO"/*)
  echo "appflow-packet: --out is inside the repo; packets are private." >&2
  echo "  use \${APPFLOW_PACKETS:-$HOME/.local/state/appflow/submissions}" >&2
  exit 2
  ;;
esac
# The stable name is a copy, not a symlink into the store: a packet has to outlive
# the artifact it was built from. `ln -sfn "$store_path"` left every submission a
# link, so a single `nix-collect-garbage` emptied them all at once — found
# 2026-11-26, when the proofline packet was a dangling link and both PDFs were
# gone. A packet is a few tens of kilobytes, and 600 keeps the street address and
# phone number out of any other reader's reach.
if [ -L "$target" ]; then
  rm -f "$target"
fi
mkdir -p "$target"
chmod 700 "$target" 2>/dev/null || true
for part in anschreiben.pdf lebenslauf.pdf selection.json; do
  if [ ! -f "$store_path/$part" ]; then
    # A part the build did not produce is not this packet's. Skipping it kept the
    # previous file in the row: a rebuild without a description left the old
    # selection.json, so the row advertised a projection from another ad, and a
    # build without a letter would have kept the letter it replaced (2026-12-04).
    if [ -f "$target/$part" ]; then
      rm -f "$target/$part"
      echo "dropped   $target/$part — not in the build above"
    fi
    continue
  fi
  cp -f "$store_path/$part" "$target/.$part.tmp"
  chmod 600 "$target/.$part.tmp"
  mv -f "$target/.$part.tmp" "$target/$part"
done
echo "packet    $target ("$(find "$target" -maxdepth 1 -type f | wc -l)" files, "$(du -sk "$target" | cut -f1)" KB)"
