#!/usr/bin/env bash
# shellcheck shell=bash
# Promote an archived newsletter into the vault as a zettel.
#
#   mail-zettel list  [--days N] [--lim N]        the batch the taxonomy tags
#   mail-zettel show  --id <messageId> [--claim …]  the note it would write
#   mail-zettel promote --id <id> --claim "…"     write the note, close the mail
#
# Four facts shape it, all measured on 2026-11-28:
#
# - The selector is the atlas `newsletter` tag (348 messages, 25 a month), not
#   `email_triage.tier = 'digest'` (4312 rows, 3047 unresolved, mostly receipts).
#   A tier judges mail, a rule tags it, and only the tag answers what a person
#   subscribed to. The tag is a row in `mail_tag_rule`, so widening it is data.
# - The note is the machine-writable half. A claim is a reader's sentence, so
#   `--claim` is required to write and there is no default: a command that
#   invented one would put prose in the vault in nobody's voice.
# - The record of a promotion is the note, never a verdict. `email_triage` is
#   UNIQUE (message_id), so a `zettel` verdict would be replaced by the next
#   classifier run; the note title carries `(m<hash of the message id>)`, and
#   that is what a second run refuses on.
# - `source:` in the frontmatter is for a person and a grep. The vault's export
#   strips frontmatter, so no graph query can read it back — the note id and the
#   archive row are the two ends, and this script is the only thing that knows
#   both. docs/email-archive.md.
set -euo pipefail

API="${EMAIL_ARCHIVE_API:-https://delphi.cloudforest-kardashev.ts.net:8450}"
# The tailnet mount, not loopback: the task runs on any fleet host, and 8083 is
# bound to delphi's loopback. A write needs no Origin from curl — the header is
# the credential the guard checks.
ZETTEL="${ZETTEL_GRAPH_API:-https://delphi.cloudforest-kardashev.ts.net:8453}"
DAYS=30
LIM=40
ID=""
CLAIM=""
APPLY=0

die() {
  printf 'mail-zettel: %s\n' "$*" >&2
  exit 2
}

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    list|show|promote) MODE="$1"; shift ;;
    --days) DAYS="$2"; shift 2 ;;
    --lim) LIM="$2"; shift 2 ;;
    --id) ID="$2"; shift 2 ;;
    --claim) CLAIM="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument '$1'" ;;
  esac
done
[ -n "${MODE:-}" ] || { usage >&2; exit 2; }

get() { curl -fsS --max-time 25 "$@"; }
write_header='X-Zettel-Write: 1'

# `-r` is what makes this a YAML double-quoted scalar rather than a jq-encoded
# one: without it the output is the JSON *of* the encoded string, which is how
# the first run wrote `title: "\"…\""` into a note.
json_str() { jq -Rn -r --arg v "$1" '$v|@json'; }

# The four fields a note is built from, read once. A message that is not in the
# archive is a refusal, not an empty note: the archive is the record.
read_message() {
  local rows
  rows=$(get --get --data-urlencode "messageId=$1" "$API/api/message-body") ||
    die "the archive did not answer for $1"
  [ "$(printf '%s' "$rows" | jq 'length')" -gt 0 ] || die "no message $1 in the archive"
  printf '%s' "$rows"
}

# 1200 characters at a word boundary: enough to recognise the issue a year later,
# short enough that the vault stays a set of notes rather than a mail copy. The
# archive keeps the whole body and is one request away.
#
# The slice is a bash substring, not `head -c`: under `pipefail` a closing reader
# signals the writer, and a 141 on the pipeline empties the assignment without a
# word — measured here on the first run, which wrote an empty excerpt.
excerpt_of() {
  local flat text
  # The archive stores html2markdown output, so an excerpt is full of image
  # syntax, tracking links and zero-width spaces. Reduce links to their text and
  # drop images: a zettel is a note, not a rendering of the sender's template.
  # The stored body is never touched — the cleaner runs on the copy.
  # `sed` for the zero-width space, never `tr -d '\342\200\213'`: tr deletes a
  # byte set, and E2 and 80 live inside most UTF-8 punctuation — measured here,
  # which turned `you’ll` into `you\x99ll`.
  # One line per paragraph first: `sed` is line-oriented, and a newsletter link
  # broken across three source lines (`[`, `DOWNLOAD`, `For Mac](url)`) is only
  # a link once its paragraph is joined.
  flat=$(printf '%s' "$1" | tr -d '\r' \
    | awk 'NF {p = (p == "" ? $0 : p " " $0); next} {if (p != "") {print p; p = ""}} END {if (p != "") print p}' \
    | sed -E 's/!\[[^]]*\]\([^)]*\)//g; s/\[([^]]*)\]\([^)]*\)/\1/g' \
    | sed 's/\xe2\x80\x8b/ /g' \
    | sed -E '/^https?:\/\/[^ ]*$/d' \
    | tr -s ' \t' ' ')
  text=$(printf '%s' "$flat" | awk 'BEGIN {n = 0} NF {if (n > 0 && n + length($0) > 1200) exit; print; n += length($0) + 2}')
  [ "$text" = "$flat" ] || text="$text…"
  if [ "${#text}" -gt 1200 ]; then
    text="${text:0:1200}"
    text="${text% *}…"
  fi
  printf '%s' "${text:-(the archive stored no body)}"
}

# One title for both ends of a promotion: it becomes the filename's slug and the
# marker a second run refuses on, so it must be computed once and passed around.
note_title() {
  printf '%s' "$(printf '%s' "$1" | jq -r '.[0].subject // "(no subject)"' | cut -c1-80) (m$2)"
}

# Every note text this script writes goes through here, so the shape is one
# decision and not two.
note_text() {
  local rows=$1 claim=$2 id=$3 subject sender sent hash title tag body
  subject=$(printf '%s' "$rows" | jq -r '.[0].subject // "(no subject)"')
  sender=$(printf '%s' "$rows" | jq -r '.[0].sender // ""')
  # The route aliases its columns camelCase, like every response on this API;
  # `sent_at` reads as null and the note says "undated" (measured on the stub).
  sent=$(printf '%s' "$rows" | jq -r '.[0].sentAt // ""' | cut -c1-10)
  body=$(printf '%s' "$rows" | jq -r '.[0].bodyPlain // ""')
  hash=$(printf '%s' "$id" | sha256sum | cut -c1-8)
  title=$(printf '%s' "$subject" | cut -c1-80)
  # The tag is the sender's domain with the punctuation folded: a taxonomy of
  # publishers is what makes the vault's tag pane useful, and the domain is the
  # one stable name a newsletter has.
  tag=$(sender_tag "$rows")

  printf -- '---\n'
  printf 'type: zettel\n'
  printf 'title: %s\n' "$(json_str "$(note_title "$rows" "$hash")")"
  printf 'created: %s\n' "$(date +%F)"
  printf 'tags: [newsletter, %s]\n' "$tag"
  printf 'source: message:%s\n' "$id"
  printf 'status: proposed\n'
  printf 'schema_version: 2\n'
  printf 'last_reviewed: %s\n' "$(date +%F)"
  printf -- '---\n\n'
  printf '# %s\n\n' "$title"
  printf '## Claim\n\n%s\n\n' "${claim:-(write the one sentence this issue earns)}"
  printf '## Excerpt\n\n%s\n\n' "$(excerpt_of "$body")"
  printf '## Source\n\n'
  printf -- '- %s, %s\n' "${sender:-unknown sender}" "${sent:-undated}"
  printf -- '- `message:%s` — the full text is the archive, not this note\n' "$id"
}

# The publisher, as a tag: the address's domain with everything but letters and
# digits folded to a dash. `unknown` rather than an empty tag, because an
# untagged note is one a tag pane cannot find.
sender_tag() {
  local sender domain
  sender=$(printf '%s' "$1" | jq -r '.[0].sender // ""')
  domain=$(printf '%s' "$sender" | sed -n 's/.*<[^@]*@\([^>]*\)>.*/\1/p')
  [ -n "$domain" ] || domain=$(printf '%s' "$sender" | sed -n 's/.*@\([A-Za-z0-9.-]*\).*/\1/p')
  [ -n "$domain" ] || domain=unknown
  printf '%s' "$(printf '%s' "$domain" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]\+/-/g; s/^-//; s/-$//')"
}

promoted_note() {
  local hash=$1
  get "$ZETTEL/graph.json" |
    jq -r --arg m "(m$hash)" \
      '[.notes[] | select(((.title // "") | ascii_downcase) | endswith($m)) | .id] | first // ""'
}

case "$MODE" in
  list)
    get "$API/api/atlas-newsletters?days=$DAYS&lim=$LIM"
    ;;
  show|promote)
    [ -n "$ID" ] || die "--id is required"
    rows=$(read_message "$ID")
    hash=$(printf '%s' "$ID" | sha256sum | cut -c1-8)
    existing=$(promoted_note "$hash")
    [ -z "$existing" ] || die "already promoted as $existing"

    if [ "$MODE" = show ]; then
      note_text "$rows" "${CLAIM:-}" "$ID"
      exit 0
    fi
    [ -n "$CLAIM" ] || die "--claim is required: a zettel's claim is a reader's sentence, not this script's"
    note=$(note_text "$rows" "$CLAIM" "$ID")
    if [ "$APPLY" != 1 ]; then
      printf '%s\n' "$note"
      printf -- '--- dry run: pass --apply to write it\n' >&2
      exit 0
    fi

    # create_note.py owns the filename (a timestamp orders the vault); this
    # script owns the text. The write surface has no create-at-an-id call, and
    # adding one to serve a caller's naming scheme is the wrong direction.
    created=$(jq -nc --arg t "$(note_title "$rows" "$hash")" --arg g "newsletter,$(sender_tag "$rows")" \
      '{title:$t, type:"zettel", tags:$g}' |
      curl -fsS --max-time 40 -H 'content-type: application/json' -H "$write_header" \
        --data @- "$ZETTEL/api/new" | jq -r '.path // ""')
    [ -n "$created" ] || die "the vault refused to create the note"

    jq -nc --arg t "$note" '{text:$t}' |
      curl -fsS --max-time 60 -H 'content-type: application/json' -H "$write_header" \
        --data @- "$ZETTEL/api/note/${created%.md}" >/dev/null ||
      die "created $created but could not write its text"

    # Closing the mail is part of promoting it: a newsletter left open in the
    # attention queue after its note exists is the same mail asked twice.
    jq -nc --arg m "$ID" '{messageId:$m}' |
      curl -fsS --max-time 20 -H 'content-type: application/json' \
        --data @- "$API/api/triage-resolve" >/dev/null ||
      printf 'mail-zettel: wrote %s, but closing the mail failed\n' "$created" >&2

    printf 'zettel: %s\n' "${created%.md}"
    ;;
esac
