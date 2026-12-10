#!/usr/bin/env bash
# shellcheck shell=bash
# Size-bounded closure export/import helpers for scripts/task/clanker.sh. The
# caller provides die, shq, api_put, api_exec and api_get plus the clanker
# path globals; tests provide fakes for the same surface. `nix-store --export`
# serializes exactly the paths it is given rather than their closure, so the
# filtered dependency-first qR order is the import-order invariant these
# helpers preserve.

closure_positive_int() {
  local name="$1" value="$2"
  case "$value" in
    ''|*[!0-9]*) die "$name must be a positive integer, not: $value" ;;
  esac
  [ "$value" -gt 0 ] || die "$name must be a positive integer, not: $value"
  printf '%s\n' "$value"
}

closure_validate_order() {
  local id="$1"
  awk '
    NR == FNR { position[$1] = FNR; next }
    $1 !~ /^\/nix\/store\/[^[:space:]]+$/ || $2 !~ /^\/nix\/store\/[^[:space:]]+$/ || NF != 2 { malformed++; next }
    !($1 in position) || !($2 in position) { outside++; next }
    $1 != $2 && position[$1] > position[$2] { violations++ }
    END {
      if (malformed || outside || violations) {
        printf "closure edge inventory malformed=%d outside=%d topological_violations=%d\n", malformed, outside, violations > "/dev/stderr"
        exit 1
      }
    }
  ' "$SOUT/$id/closure.paths" "$SOUT/$id/closure.edges"
}

closure_write_missing_chunks() {
  local id="$1" missing_count="$2" max_bytes="$3"
  local sizes="$SOUT/$id/closure.sizes" missing="$SOUT/$id/missing.paths"
  rm -f "$SOUT/$id"/export-chunk-*.paths "$SOUT/$id/export-chunk-count"
  awk -v max="$max_bytes" -v want="$missing_count" -v prefix="$SOUT/$id/export-chunk-" '
    NR == FNR { missing[$1] = 1; next }
    missing[$2] {
      size = $1 + 0
      if (chunk == 0 || (bytes > 0 && bytes + size > max)) {
        chunk++
        bytes = 0
      }
      print $2 > sprintf("%s%03d.paths", prefix, chunk)
      bytes += size
      selected++
    }
    END {
      if (selected != want) {
        printf "closure size inventory covers %d of %d missing paths\n", selected, want > "/dev/stderr"
        exit 1
      }
      printf "%d\n", chunk > prefix "count"
    }
  ' "$missing" "$sizes"
}

closure_import_chunks() {
  local id="$1" nixstore="$2" chunk_count="$3"
  local chunk_timeout chunk_file chunk_index chunk_paths export_inner export_runner remote_paths remote_script remote_runner remote_gz remote_gz_tmp local_gz processed=0
  chunk_timeout="$(closure_positive_int CLANKER_CLOSURE_CHUNK_TIMEOUT "${CLANKER_CLOSURE_CHUNK_TIMEOUT:-300}")"
  for chunk_file in "$SOUT/$id"/export-chunk-*.paths; do
    [ -e "$chunk_file" ] || die "closure chunk inventory is missing"
    chunk_index="${chunk_file##*/export-chunk-}"
    chunk_index="${chunk_index%.paths}"
    chunk_paths="$(wc -l <"$chunk_file")"
    remote_paths="$JOBS/$id/export-$chunk_index.paths"
    remote_script="$JOBS/$id/docker-export-$chunk_index.sh"
    remote_gz="$JOBS/$id/closure-$chunk_index.nar.gz"
    local_gz="$SOUT/$id/closure-$chunk_index.nar.gz"
    api_put "$chunk_file" "$remote_paths"
    export_inner="$(mktemp)"
    cat >"$export_inner" <<EOF
set -eu
$nixstore --export \$(cat /job/export-$chunk_index.paths)
EOF
    api_put "$export_inner" "$remote_script" 0700
    rm -f "$export_inner"
    remote_runner="$JOBS/$id/run-export-$chunk_index.sh"
    remote_gz_tmp="$remote_gz.tmp"
    export_runner="$(mktemp)"
    cat >"$export_runner" <<EOF
set -uo pipefail
rm -f $(shq "$remote_gz_tmp")
if bash $CONTAINER_RUNNER $(shq "$JOBS/$id") $(shq "/data/src/$id") $(shq "$DOCKER_OVERLAY") $(shq "$DOCKER_IMAGE") docker-export-$chunk_index.sh | gzip -1 >$(shq "$remote_gz_tmp"); then
  mv $(shq "$remote_gz_tmp") $(shq "$remote_gz")
else
  rc=\$?
  rm -f $(shq "$remote_gz_tmp")
  exit "\$rc"
fi
EOF
    api_put "$export_runner" "$remote_runner" 0700
    rm -f "$export_runner"
    if ! (export INSTABOX_EXEC_TIMEOUT="$chunk_timeout"; api_exec "bash $(shq "$remote_runner")" >/dev/null); then
      die "closure chunk $chunk_index/$chunk_count export failed or timed out; rerunning resumes because imported chunks stay in the local store"
    fi
    if ! api_get "$remote_gz" "$local_gz"; then
      die "closure chunk $chunk_index/$chunk_count download failed; rerunning resumes because imported chunks stay in the local store"
    fi
    if ! gzip -dc "$local_gz" | nix-store --import; then
      die "closure chunk $chunk_index/$chunk_count import failed; imported chunks stay in the local store"
    fi
    rm -f "$local_gz"
    api_exec "rm -f $(shq "$remote_gz") $(shq "$remote_paths") $(shq "$remote_script") $(shq "$remote_runner")" >/dev/null 2>&1 || true
    processed=$((processed + 1))
    printf 'imported closure chunk %s/%s (%s paths)\n' "$chunk_index" "$chunk_count" "$chunk_paths"
  done
  [ "$processed" -eq "$chunk_count" ] || die "processed $processed closure chunks, expected $chunk_count"
}
