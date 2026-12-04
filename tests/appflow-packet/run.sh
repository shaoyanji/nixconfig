#!/usr/bin/env bash
# Fixture for the packet store's durability (2026-11-26).
#
# A packet used to be `ln -sfn <store path> submissions/<id>`, so one
# `nix-collect-garbage` emptied submissions that nobody had rebuilt — the
# proofline packet was a dangling link and both PDFs were gone. The stable name is
# a copy now, mode 600 because a packet carries a street address and a phone
# number, and `--repair` migrates rows built the old way.
#
# Cases, each one a way the rule can silently fail:
#   1. a live link is materialized, and stays a real directory afterwards;
#   2. files landed in a row by hand (a PR draft) survive the rebuild;
#   3. a dangling link is refused and named, not passed over;
#   4. a row that is already a directory is left untouched;
#   5. a row with no tailored letter fails and is named, even when the generic
#      letter.json exists — the CV-only packet appflow-send refused;
#   6. a row with letters/<id>.json builds, and its own letter is the one copied;
#   7. an explicit --letter naming a missing file fails and names it;
#   8. --example still builds from the fictional corpus;
#   9. a rebuild whose artifact carries no selection.json drops the previous
#      projection instead of leaving it in the row;
#   10. a row whose status is Dropped is refused, and spends no build.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$repo/scripts/task/appflow-packet.sh"

[ -f "$script" ] || { echo "fixture: no appflow-packet.sh" >&2; exit 2; }
command -v cmp >/dev/null || { echo "fixture: no cmp" >&2; exit 2; }

fail=0
note() { if [ "$1" = ok ]; then echo "ok   $2"; else echo "FAIL $2"; shift 2; fail=1; fi; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

packets="$tmp/submissions"
artifact="$tmp/artifact"
mkdir -p "$packets" "$artifact"
printf 'letter bytes' >"$artifact/anschreiben.pdf"
printf 'cv bytes' >"$artifact/lebenslauf.pdf"
printf '{"projects":{"kept":[]}}' >"$artifact/selection.json"

# A row built by the old builder: a conjunctive link into the store artifact.
ln -s "$artifact" "$packets/linked-row"

# A row that is already a directory, with a file the builder never wrote.
mkdir -p "$packets/dir-row"
printf 'pr draft\n' >"$packets/dir-row/pr-270.md"
chmod 644 "$packets/dir-row/pr-270.md"; chmod 755 "$packets/dir-row"

out="$(APPFLOW_PACKETS="$packets" bash "$script" --repair 2>&1)"
rc=$?

if [ $rc -eq 0 ]; then note ok "repair of live links exits 0"; else note fail "repair of live links exits 0"; fi

if [ -L "$packets/linked-row" ]; then
  note fail "a live link is materialized into a real directory"
elif [ -d "$packets/linked-row" ]; then
  note ok "a live link is materialized into a real directory"
else
  note fail "a live link is materialized into a real directory"
fi

if cmp -s "$artifact/anschreiben.pdf" "$packets/linked-row/anschreiben.pdf"; then
  note ok "the letter survives the copy"
else
  note fail "the letter survives the copy"
fi

mode="$(stat -c %a "$packets/linked-row/anschreiben.pdf" 2>/dev/null)"
if [ "$mode" = 600 ]; then note ok "the copy is mode 600"; else note fail "the copy is mode 600 (got $mode)"; fi

if [ "$(cat "$packets/dir-row/pr-270.md" 2>/dev/null)" = "pr draft" ]; then
  note ok "a hand-written file in a directory row is untouched"
else
  note fail "a hand-written file in a directory row is untouched"
fi

mode="$(stat -c %a "$packets/dir-row/pr-270.md" 2>/dev/null)"
if [ "$mode" = 600 ]; then note ok "a directory row is tightened to 600"; else note fail "a directory row is tightened to 600 (got $mode)"; fi

mode="$(stat -c %a "$packets/dir-row" 2>/dev/null)"
if [ "$mode" = 700 ]; then note ok "a directory row is tightened to 700"; else note fail "a directory row is tightened to 700 (got $mode)"; fi

# The failure that motivated the rule: the artifact is gone, the link still looks
# like an application.
rm -rf "$artifact"
ln -s "$artifact" "$packets/dead-row"
out="$(APPFLOW_PACKETS="$packets" bash "$script" --repair 2>&1)"
rc=$?
if [ $rc -ne 0 ]; then note ok "a dangling link fails the repair"; else note fail "a dangling link fails the repair"; fi
if grep -q 'dead-row' <<<"$out" ; then
  note ok "the dangling row is named"
else
  note fail "the dangling row is named"
fi

# Repair must not invent files for a surviving row.
if [ -f "$packets/linked-row/anschreiben.pdf" ]; then
  note ok "a materialized row keeps its files when a sibling dies"
else
  note fail "a materialized row keeps its files when a sibling dies"
fi

# The letter gate: a row is built with its own letter or not at all (2026-12-04).
# `--id` used to fall back to the generic `letter.json`, and with neither it built
# the CV alone, so `appflow-send` refused the packet as incomplete and the row was
# rebuilt by hand. curl and nix are stubbed: the row is a fixture JSON and the
# build is a directory the stub already holds, so this spends no build budget.
lcfg="$tmp/lcfg"
lbin="$tmp/bin"
packets="$tmp/letter-submissions"
store="$tmp/lstore"
mkdir -p "$lcfg/letters" "$lbin" "$store"

jq -n '{basics:{name:"Beispiel",label:"Plattform",email:"a@example.com",summary:"s"},work:[],education:[],skills:[],projects:[]}' \
  >"$lcfg/resume.json"
printf '{"basics":{"phone":"+49 30 000000","location":{"address":"Musterstr. 1"}}}' >"$lcfg/pii.json"
printf '{"salutation":"Sehr geehrte Damen und Herren"}' >"$lcfg/letters/with-letter.json"
printf 'letter bytes' >"$store/anschreiben.pdf"
printf 'cv bytes' >"$store/lebenslauf.pdf"
printf '{"work":[{"kept":1,"of":2}],"projects":{"kept":[],"dropped":[]}}' >"$store/selection.json"

cat >"$lbin/curl" <<'SH'
#!/usr/bin/env bash
# The row `application-get` answers: no pages, no language, so German. The
# dropped row carries the status that refuses a build.
case "$*" in
*id=dropped-row*)
  printf '%s' '[{"id":"dropped-row","company":"Beispiel AG","role":"SRE","applyUrl":"","language":"de","status":"Dropped 2026-11-24 (lead review)"}]'
  ;;
*)
  printf '%s' '[{"id":"with-letter","company":"Beispiel GmbH","role":"Platform Engineer","applyUrl":"","language":"de"}]'
  ;;
esac
SH
cat >"$lbin/nix" <<'SH'
#!/usr/bin/env bash
# `nix build --print-out-paths`: the files are already in the fixture store.
printf '%s\n' "$APPFLOW_TEST_STORE"
SH
chmod +x "$lbin/curl" "$lbin/nix"

packet_run() {
  PATH="$lbin:$PATH" APPFLOW_CONFIG="$lcfg" APPFLOW_PACKETS="$packets" \
    APPFLOW_TEST_STORE="${APPFLOW_TEST_STORE:-$store}" bash "$script" "$@" 2>&1
}

# A generic letter is the fallback for a corpus probe, never for a row.
printf '{"salutation":"generic"}' >"$lcfg/letter.json"
out="$(packet_run --id no-letter)"
rc=$?
if [ $rc -ne 0 ]; then note ok "a row with no tailored letter fails"; else note fail "a row with no tailored letter fails"; fi
if grep -q 'no-letter' <<<"$out" && grep -q 'letters/no-letter.json' <<<"$out"; then
  note ok "the missing tailored letter is named"
else
  note fail "the missing tailored letter is named"
fi
if grep -q '^artifact' <<<"$out"; then
  note fail "no build is attempted without a letter"
else
  note ok "no build is attempted without a letter"
fi
if [ -e "$packets/no-letter" ]; then
  note fail "no packet is installed without a letter"
else
  note ok "no packet is installed without a letter"
fi

out="$(packet_run --id with-letter --language de)"
rc=$?
if [ $rc -eq 0 ]; then note ok "a tailored letter builds the packet"; else note fail "a tailored letter builds the packet"; fi
if [ "$(cat "$packets/with-letter/anschreiben.pdf" 2>/dev/null)" = "letter bytes" ]; then
  note ok "the row's own letter is the one copied"
else
  note fail "the row's own letter is the one copied"
fi

out="$(packet_run --id with-letter --letter "$tmp/nope.json")"
rc=$?
if [ $rc -ne 0 ]; then note ok "an explicit --letter that is missing fails"; else note fail "an explicit --letter that is missing fails"; fi
if grep -q 'nope.json' <<<"$out"; then
  note ok "the missing --letter is named"
else
  note fail "the missing --letter is named"
fi

out="$(packet_run --example)"
rc=$?
if [ $rc -eq 0 ]; then note ok "--example builds with its fictional letter"; else note fail "--example builds with its fictional letter"; fi

# A part the new artifact does not carry must leave the row (2026-12-04).
printf 'a description\n' >"$tmp/jd.txt"
packet_run --id with-letter --language de --jd "$tmp/jd.txt" >/dev/null
if [ -f "$packets/with-letter/selection.json" ]; then
  note ok "a build with a description lands its projection"
else
  note fail "a build with a description lands its projection"
fi

store2="$tmp/lstore2"
mkdir -p "$store2"
printf 'letter bytes' >"$store2/anschreiben.pdf"
printf 'cv bytes' >"$store2/lebenslauf.pdf"
out="$(APPFLOW_TEST_STORE="$store2" packet_run --id with-letter --language de)"
rc=$?
if [ $rc -eq 0 ]; then note ok "a rebuild without a description still builds"; else note fail "a rebuild without a description still builds"; fi
if [ -e "$packets/with-letter/selection.json" ]; then
  note fail "a stale projection is dropped from the row"
else
  note ok "a stale projection is dropped from the row"
fi
if [ "$(cat "$packets/with-letter/anschreiben.pdf" 2>/dev/null)" = "letter bytes" ]; then
  note ok "the rebuild keeps the letter it did build"
else
  note fail "the rebuild keeps the letter it did build"
fi

# A dropped row is not an application (2026-12-04): the ionq row was dropped at
# lead review and kept a letter written for another employer, so a build for it is
# refused before it spends one.
out="$(packet_run --id dropped-row)"
rc=$?
if [ $rc -ne 0 ]; then note ok "a dropped row is refused"; else note fail "a dropped row is refused"; fi
if grep -q 'Dropped 2026-11-24' <<<"$out"; then
  note ok "the dropped status is quoted"
else
  note fail "the dropped status is quoted"
fi
if grep -q '^artifact' <<<"$out"; then
  note fail "a dropped row spends no build"
else
  note ok "a dropped row spends no build"
fi
if [ -e "$packets/dropped-row" ]; then
  note fail "a dropped row installs no packet"
else
  note ok "a dropped row installs no packet"
fi

if [ $fail -eq 0 ]; then echo "appflow-packet fixture: every case behaves"; fi
exit $fail
