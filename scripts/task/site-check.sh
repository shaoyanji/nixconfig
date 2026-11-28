#!/usr/bin/env bash
# scripts/task/site-check.sh — assert the crawlable surface of a published site.
#
#   site-check.sh HOST [PATH...]
#
# Resolves through 1.1.1.1 and pins the answer with --resolve. This fleet's local
# resolver keeps a cached NXDOMAIN for hostnames added to Cloudflare the same day,
# which makes a healthy site look dead. SCHEME/PORT/IP point the same gate at a
# loopback stand-in: a fixture cannot edit /etc/hosts, and a crawlable surface is
# a parse, which is what `checks:site:check:test` drives. Checks each page, its advertised og:image,
# robots.txt and sitemap.xml, then exits non-zero on any failure.
set -uo pipefail

host=${1:?usage: site-check.sh HOST [PATH...]}
shift
[ "$#" -eq 0 ] && set -- /

# A loopback stand-in has to supply the three things a real host implies: the
# scheme, the port dialled, and the address pinned. All three unset is the
# production call, unchanged.
SCHEME=${SCHEME:-https}
PORT=${PORT:-}
IP=${IP:-}
origin="$SCHEME://$host${PORT:+:$PORT}"

ip=$IP
if [ -z "$ip" ]; then
  ip=$(dig +short @1.1.1.1 "$host" | grep -E '^[0-9]' | sed -n 1p)
  if [ -z "$ip" ]; then
    echo "FAIL $host: 1.1.1.1 returns no A record"
    exit 1
  fi
fi

ok=0
bad=0
verdict() {
  if [ "$1" -eq 0 ]; then
    printf 'ok   %s\n' "$2"
    ok=$((ok + 1))
  else
    printf 'FAIL %s\n' "$2"
    bad=$((bad + 1))
  fi
}

get() { curl -s --max-time 25 --resolve "$host:${PORT:-443}:$ip" "$origin$1"; }
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 25 --resolve "$host:${PORT:-443}:$ip" "$origin$1"; }

for path in "$@"; do
  page=$(get "$path")
  status=$(code "$path")
  if [ "$status" = "200" ]; then verdict 0 "$host$path returns 200 (got $status)"; else verdict 1 "$host$path returns 200 (got $status)"; fi
  # Every advertisement this gate holds a page to is an HTML tag, and HTML gives
  # attribute order and quote style no meaning: rel=canonical, name=robots,
  # hreflang and the og:image card were read as anchored substrings, so a tag in
  # the other order or with single quotes read as missing. One parse answers all
  # four, and it costs one python per page instead of four shells.
  facts=$(printf '%s' "$page" | python3 -c '
import re, sys
q = "\"" + chr(39)
body = sys.stdin.read()


def attr(tag, names):
    for n in names:
        m = re.search(n + "\\s*=\\s*[" + q + "]([^" + q + "]*)[" + q + "]", tag, re.I)
        if m:
            return m.group(1)
    return ""


og = ""
canonical = indexed = de = 0
for tag in re.findall("<[a-zA-Z][^>]*>", body):
    low = tag.lower()
    if low.startswith("<link"):
        if "canonical" in attr(tag, ["rel"]).lower().split():
            canonical = 1
        if attr(tag, ["hreflang"]).lower() == "de":
            de = 1
    elif low.startswith("<meta"):
        role = attr(tag, ["property", "name"]).lower()
        if role == "og:image" and not og:
            og = attr(tag, ["content"])
        elif role == "robots" and re.search("(?:^|[\\s,;])index(?:$|[\\s,;])", attr(tag, ["content"]).lower()):
            indexed = 1
print("\t".join([og, str(canonical), str(indexed), str(de)]))
')
  IFS=$'\t' read -r og canonical indexed de <<<"$facts"
  [ "$canonical" = 1 ]
  verdict $? "$host$path has rel=canonical"
  if [ -n "$og" ]; then verdict 0 "$host$path has og:image"; else verdict 1 "$host$path has og:image"; fi
  [ "$indexed" = 1 ]
  verdict $? "$host$path asks to be indexed"
  [ "$de" = 1 ]
  verdict $? "$host$path carries hreflang alternates"

  if [ -z "$og" ]; then
    verdict 1 "$host$path advertises no og:image"
  else
    case "$og" in
      "$origin"/*)
        got=$(curl -s -o /dev/null -w '%{http_code} %{content_type}' --max-time 25 --resolve "$host:${PORT:-443}:$ip" "$og")
        if [ "$got" = "200 image/png" ]; then verdict 0 "$og serves 200 image/png (got $got)"; else verdict 1 "$og serves 200 image/png (got $got)"; fi
        ;;
      *)
        verdict 1 "$og is not served from $host"
        ;;
    esac
  fi
done

robots=$(get /robots.txt)
# An empty body is a failed fetch, not a permissive robots.txt: without this the
# `Disallow: /` branch below records a pass for a site that answered nothing.
# CRLF is stripped first so a value does not end in \r on a file saved on Windows,
# and a UTF-8 BOM is stripped because it is invisible on screen but part of the
# first line's directive name, which would hide a valid `Sitemap:` on line one.
if [ -n "$robots" ]; then
  verdict 0 "$host/robots.txt answered a body"
else
  verdict 1 "$host/robots.txt answered a body"
fi
robots=${robots//$'\r'/}
bom=$'\xef\xbb\xbf'
robots=${robots#"$bom"}
# Directive names are case-insensitive and the spacing after the colon is not
# guaranteed: `sitemap:` is valid, and `Disallow:/` blocks every crawler exactly
# as `Disallow: /` does. Read the file once, normalised — the two anchored greps
# that used to sit here were wrong in opposite directions, one failing a site that
# names its sitemap and the other passing one that blocks every crawler.
robots_directive() { # NAME -> one trimmed value per matching directive
  printf '%s\n' "$robots" | awk -v want="$1" '
    /^[[:space:]]*#/ { next }
    {
      i = index($0, ":")
      if (!i) next
      name = substr($0, 1, i - 1)
      gsub(/[[:space:]]/, "", name)
      if (tolower(name) != tolower(want)) next
      value = substr($0, i + 1)
      gsub(/^[[:space:]]+/, "", value)
      gsub(/[[:space:]]+$/, "", value)
      print value
    }'
}
if [ -n "$(robots_directive Sitemap)" ]; then
  verdict 0 "$host/robots.txt names a sitemap"
else
  verdict 1 "$host/robots.txt names a sitemap"
fi
# Read the values in the shell rather than piping into `grep -q`: a grep that
# exits on its first match can signal the writer and make `pipefail` report the
# pipeline as failed, which would read as "does not block everything".
blocks=0
while IFS= read -r value; do
  [ "$value" = "/" ] && blocks=1
done <<<"$(robots_directive Disallow)"
if [ "$blocks" = 1 ]; then
  verdict 1 "$host/robots.txt blocks everything (Disallow: /)"
else
  verdict 0 "$host/robots.txt does not block everything"
fi

sitemap=$(get /sitemap.xml)
printf '%s' "$sitemap" | python3 -c 'import sys, xml.dom.minidom; xml.dom.minidom.parseString(sys.stdin.read())' 2>/dev/null
verdict $? "$host/sitemap.xml parses as XML"
# One `<loc>` per line is a convention, not the format: `grep -c` counts lines,
# so a generator that writes its sitemap on one line read as a single URL.
locs=$(printf '%s' "$sitemap" | grep -o '<loc>' | wc -l | tr -d ' ')
[ "$locs" -ge 2 ]
verdict $? "$host/sitemap.xml lists $locs URLs (want at least 2)"

printf '\n%s: %d ok, %d failed\n' "$host" "$ok" "$bad"
[ "$bad" -eq 0 ]
