#!/usr/bin/env bash
# Dynamic fixture for clanker's closure chunker. Fake InstaBox transport and
# nix-store import record their order; the fixture proves size-bounded chunks,
# one export/download/import cycle at a time, no monolithic missing-path export,
# and failure of an incomplete size inventory.
#
# Exit: 0 every case behaves, 1 a case regressed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
if ! command -v awk >/dev/null || ! command -v gzip >/dev/null; then
  echo "fixture: need awk and gzip" >&2
  exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

SOUT="$tmp/out"
JOBS=/data/jobs
CONTAINER_RUNNER=/data/clanker-container.sh
DOCKER_OVERLAY=/data/nix-overlay
DOCKER_IMAGE=fixture-image
order="$tmp/order"
id=t
mkdir -p "$SOUT/$id"
: >"$order"
fail_chunk=002

die() {
  echo "clanker: $*" >&2
  exit 1
}

shq() {
  printf '%q' "$1"
}

api_put() {
  local local_file="$1" remote="$2" base copy
  base="${remote##*/}"
  printf 'put-%s\n' "$base" >>"$order"
  case "$base" in
    *export-*.sh)
      copy="$tmp/$base"
      cp "$local_file" "$copy"
      ;;
  esac
}

api_exec() {
  local cmd="$1" rest idx
  if [[ "$cmd" == rm\ -f*closure-*.nar.gz* ]]; then
    rest="${cmd##*closure-}"
    idx="${rest%%.nar.gz*}"
    printf 'cleanup-%s\n' "$idx" >>"$order"
    return 0
  fi
  if [[ "$cmd" == *run-export-*.sh* ]]; then
    rest="${cmd##*run-export-}"
    idx="${rest%%.sh*}"
    printf 'export-%s timeout=%s\n' "$idx" "${INSTABOX_EXEC_TIMEOUT:-missing}" >>"$order"
    [ "$idx" != "$fail_chunk" ]
    return
  fi
  echo "fixture: unexpected api_exec: $cmd" >&2
  return 1
}

api_get() {
  local remote="$1" dest="$2" rest idx
  rest="${remote##*closure-}"
  idx="${rest%%.nar.gz*}"
  printf 'download-%s\n' "$idx" >>"$order"
  printf 'fake nar %s\n' "$idx" | gzip -1 >"$dest"
}

nix-store() {
  local payload idx
  [ "${1:-}" = "--import" ] || return 1
  payload="$(cat)"
  idx="${payload##* }"
  printf 'import-%s\n' "$idx" >>"$order"
}

. "$repo/scripts/task/lib/clanker-closure.sh"

cat >"$SOUT/$id/missing.paths" <<'PATHS'
/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-a
/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-b
/nix/store/cccccccccccccccccccccccccccccccc-c
/nix/store/dddddddddddddddddddddddddddddddd-d
/nix/store/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-e
PATHS
cat >"$SOUT/$id/closure.sizes" <<'SIZES'
10	/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-a
60	/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-b
50	/nix/store/cccccccccccccccccccccccccccccccc-c
40	/nix/store/dddddddddddddddddddddddddddddddd-d
1000	/nix/store/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-e
SIZES
cp "$SOUT/$id/missing.paths" "$SOUT/$id/closure.paths"
cat >"$SOUT/$id/closure.edges" <<'EDGES'
/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-a	/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-b
/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-b	/nix/store/cccccccccccccccccccccccccccccccc-c
/nix/store/cccccccccccccccccccccccccccccccc-c	/nix/store/dddddddddddddddddddddddddddddddd-d
EDGES

fail=0
if closure_validate_order "$id"; then
  echo "ok   dependency-first closure order is accepted"
else
  echo "FAIL valid closure order was refused"
  fail=1
fi
if closure_write_missing_chunks "$id" 5 100; then
  echo "ok   size-bounded chunk inventory written"
else
  echo "FAIL chunk inventory: closure_write_missing_chunks returned nonzero"
  fail=1
fi

chunk_count="$(cat "$SOUT/$id/export-chunk-count" 2>/dev/null)"
if [ "$chunk_count" = 3 ] &&
  [ "$(wc -l <"$SOUT/$id/export-chunk-001.paths")" = 2 ] &&
  [ "$(wc -l <"$SOUT/$id/export-chunk-002.paths")" = 2 ] &&
  [ "$(wc -l <"$SOUT/$id/export-chunk-003.paths")" = 1 ] &&
  grep -Fqx '/nix/store/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-e' "$SOUT/$id/export-chunk-003.paths"; then
  echo "ok   100-byte ceiling packs chunks and isolates the oversize path"
else
  echo "FAIL chunk inventory shape: count=$chunk_count"
  fail=1
fi

if (closure_import_chunks "$id" /nix/store/nix-store 3) >"$tmp/fail.out" 2>"$tmp/fail.err"; then
  echo "FAIL seeded chunk-002 export failure was accepted"
  fail=1
elif grep -q 'chunk 002/3 export failed' "$tmp/fail.err" &&
  grep -q 'rerunning resumes' "$tmp/fail.err" &&
  grep -q '^import-001$' "$order" &&
  ! grep -q '^import-002$' "$order"; then
  echo "ok   export failure keeps earlier imports and names resume"
else
  echo "FAIL seeded export failure semantics"; cat "$tmp/fail.err"; cat "$order"; fail=1
fi

: >"$order"
fail_chunk=
if closure_import_chunks "$id" /nix/store/nix-store 3 >"$tmp/import.out" 2>"$tmp/import.err"; then
  echo "ok   chunk import loop completed against fake transport"
else
  echo "FAIL import loop: rc nonzero"; cat "$tmp/import.err"; fail=1
fi

grep -E '^(export|download|import|cleanup)-' "$order" >"$tmp/cycle-order" || true
cat >"$tmp/cycle-expected" <<'ORDER'
export-001 timeout=300
download-001
import-001
cleanup-001
export-002 timeout=300
download-002
import-002
cleanup-002
export-003 timeout=300
download-003
import-003
cleanup-003
ORDER
if cmp -s "$tmp/cycle-expected" "$tmp/cycle-order"; then
  echo "ok   each chunk is downloaded and imported before the next export"
else
  echo "FAIL cycle order:"; cat "$tmp/cycle-order"; fail=1
fi

if ! grep -q '^put-missing.paths$' "$order" &&
  grep -Fq '/nix/store/nix-store --export $(cat /job/export-001.paths)' "$tmp/docker-export-001.sh" &&
  grep -Fq 'set -uo pipefail' "$tmp/run-export-001.sh" &&
  grep -Fq 'gzip -1' "$tmp/run-export-001.sh" &&
  grep -Fq 'mv /data/jobs/t/closure-001.nar.gz.tmp /data/jobs/t/closure-001.nar.gz' "$tmp/run-export-001.sh"; then
  echo "ok   export scripts address chunks and atomically publish pipefail-checked archives"
else
  echo "FAIL export script shape"; fail=1
fi

if ! compgen -G "$SOUT/$id/closure-*.nar.gz" >/dev/null; then
  echo "ok   local chunk archives are removed after import"
else
  echo "FAIL local chunk archives remain"; fail=1
fi

cp "$SOUT/$id/closure.sizes" "$SOUT/$id/closure.sizes.broken"
sed -i '2d' "$SOUT/$id/closure.sizes.broken"
mv "$SOUT/$id/closure.sizes.broken" "$SOUT/$id/closure.sizes"
if closure_write_missing_chunks "$id" 5 100 >/dev/null 2>"$tmp/broken.err"; then
  echo "FAIL incomplete size inventory was accepted"
  fail=1
elif grep -q 'covers 4 of 5 missing paths' "$tmp/broken.err"; then
  echo "ok   incomplete size inventory is refused"
else
  echo "FAIL incomplete inventory error did not name coverage"; cat "$tmp/broken.err"; fail=1
fi

cat >"$SOUT/$id/closure.edges" <<'EDGES'
/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-b	/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-a
EDGES
if closure_validate_order "$id" >/dev/null 2>"$tmp/order.err"; then
  echo "FAIL dependency-last closure order was accepted"
  fail=1
elif grep -q 'topological_violations=1' "$tmp/order.err"; then
  echo "ok   dependency-last closure order is refused"
else
  echo "FAIL closure order error did not count the violation"; cat "$tmp/order.err"; fail=1
fi

if ! grep -Fq '$nixstore --export \$(cat /job/missing.paths)' "$repo/scripts/task/clanker.sh" &&
  grep -Fq 'INSTABOX_API_MAX_TIME=$((timeout_seconds + 30))' "$repo/scripts/task/instabox.sh"; then
  echo "ok   monolithic export is gone and exec curl timeout follows timeoutSeconds"
else
  echo "FAIL source contract: monolithic export or fixed exec curl ceiling remains"
  fail=1
fi

[ "$fail" = 0 ] && echo "clanker-closure:test: all cases pass"
exit "$fail"
