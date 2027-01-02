#!/usr/bin/env bash
# image-daily-verify.sh — end-to-end publish verification without spending or deploying.
#
# Read-only checks:
#   1. the publish gate (`image-daily.sh gate`)
#   2. urls.tsv projects row-for-row into the local manifest (`images-check.sh`)
#   3. the Go `manifest` projection of urls.tsv agrees with published/manifest.json
#   4. the served bountystash-assets manifest carries every local asset (same count/paths/URLs)
#   5. every URL is a Cloudinary delivery URL, never a session-gated render URL
#   6. a small sample of delivery URLs answers 200 image/* from Cloudinary
#
# This never calls publish, upload, cpg, Seedream, or deploy.
# Env: PROJECT=bountystash-assets, SERVED_URL=, SKIP_SERVED=1, HEAD_SAMPLE=2,
#      IMAGES_ROOT=.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export IMAGE_DAILY_NO_BRIEFS=1
# shellcheck source=image-daily-lib.sh
source "$here/image-daily-lib.sh"

cmd_verify() {
  need jq curl
  local fail=0 project=${PROJECT:-bountystash-assets}
  local served_url=${SERVED_URL:-https://$project.pages.dev/manifest.json}
  local urls=$IMAGES_ROOT/published/urls.tsv man=$IMAGES_ROOT/published/manifest.json
  local cli
  cli=$(image_daily_cli)
  tmp=$(mktemp -d) || die "verify: no temp dir"
  trap 'rm -rf "${tmp:-}"' EXIT

  # 1. structure gate
  if bash "$here/image-daily.sh" gate >/dev/null 2>"$tmp/gate.err"; then
    printf 'PASS verify: publish structure gate\n'
  else
    printf 'FAIL verify: publish structure gate\n'; sed 's/^/  /' "$tmp/gate.err"; fail=1
  fi

  # 2. local tree present and row/manifest parity
  if [ ! -s "$urls" ] || [ ! -s "$man" ]; then
    printf 'FAIL verify: no local image tree at %s/published (urls.tsv and manifest.json required)\n' "$IMAGES_ROOT"
    exit 1
  fi
  if IMAGES_ROOT="$IMAGES_ROOT" bash "$repo/scripts/task/images-check.sh" >"$tmp/check.out" 2>"$tmp/check.err"; then
    printf 'PASS verify: images-check rows == manifest assets, delivery URLs match\n'
  else
    printf 'FAIL verify: images-check\n'; sed 's/^/  /' "$tmp/check.err" "$tmp/check.out"; fail=1
  fi

  # 3. Go manifest projection agrees with the committed local manifest
  if "$cli" manifest --root "$IMAGES_ROOT" --repo "$repo" >"$tmp/projected.json" 2>"$tmp/proj.err"; then
    jq -S '{count, assets: [.assets[] | {path, url}]}' "$tmp/projected.json" >"$tmp/proj.norm" 2>/dev/null || true
    jq -S '{count, assets: [.assets[] | {path, url}]}' "$man" >"$tmp/man.norm" 2>/dev/null || true
    if [ -s "$tmp/proj.norm" ] && cmp -s "$tmp/proj.norm" "$tmp/man.norm"; then
      printf 'PASS verify: manifest projection of urls.tsv matches published/manifest.json (%s assets)\n' "$(jq -r '.count' "$man")"
    else
      printf 'FAIL verify: published/manifest.json differs from urls.tsv projection\n'; fail=1
    fi
  else
    printf 'FAIL verify: Go manifest projection failed\n'; sed 's/^/  /' "$tmp/proj.err"; fail=1
  fi

  # 4. served manifest parity
  if [ "${SKIP_SERVED:-0}" = "1" ]; then
    printf 'SKIP verify: served manifest check (SKIP_SERVED=1)\n'
  else
    if curl -fsS --max-time 30 -o "$tmp/served.json" "$served_url" 2>"$tmp/served.err"; then
      jq -S '[.assets[] | {path, url}] | sort_by(.path)' "$tmp/served.json" >"$tmp/served.norm" 2>/dev/null || true
      jq -S '[.assets[] | {path, url}] | sort_by(.path)' "$man" >"$tmp/local.norm" 2>/dev/null || true
      local_count=$(jq -r '.count // 0' "$man" 2>/dev/null || echo 0)
      served_count=$(jq -r '.count // 0' "$tmp/served.json" 2>/dev/null || echo 0)
      if [ "$local_count" = "$served_count" ] && cmp -s "$tmp/local.norm" "$tmp/served.norm"; then
        printf 'PASS verify: %s serves %s assets matching local manifest\n' "$project" "$served_count"
      else
        printf 'FAIL verify: served manifest differs (local %s, served %s at %s)\n' "$local_count" "$served_count" "$served_url"
        fail=1
      fi
    else
      printf 'FAIL verify: could not fetch served manifest %s\n' "$served_url"; sed 's/^/  /' "$tmp/served.err"; fail=1
    fi
  fi

  # 5. delivery-URL contract
  if jq -e '[.assets[].url] | all(test("^https://res\\.cloudinary\\.com/[^/]+/image/upload/") and (contains("chatplayground") | not) and (contains("/api/files/") | not))' "$man" >/dev/null 2>&1; then
    printf 'PASS verify: every manifest URL is a Cloudinary delivery URL\n'
  else
    printf 'FAIL verify: manifest contains a non-delivery or session-gated URL\n'; fail=1
  fi

  # 6. sample delivery URLs answer 200 image/*
  local sample=${HEAD_SAMPLE:-2} checked=0 bad=0 url out code ctype
  if [ "$sample" -gt 0 ]; then
    while IFS= read -r url; do
      [ -n "$url" ] || continue
      checked=$((checked + 1))
      out=$(curl -sS -I -L --max-time 20 -o /dev/null -w '%{http_code} %{content_type}' "$url" 2>/dev/null || printf '000 error/none')
      code=${out%% *}; ctype=${out#* }
      case "$code $ctype" in
        "200 image/"*) ;;
        *) printf 'FAIL verify: delivery URL %s answered %s\n' "$url" "$out"; bad=$((bad + 1)) ;;
      esac
      [ "$checked" -ge "$sample" ] && break
    done < <(jq -r '.assets[].url' "$man")
    if [ "$bad" -eq 0 ] && [ "$checked" -gt 0 ]; then
      printf 'PASS verify: %s sampled Cloudinary delivery URL(s) answer 200 image/*\n' "$checked"
    else
      [ "$bad" -eq 0 ] && { printf 'FAIL verify: no delivery URL sampled\n'; bad=1; }
      fail=1
    fi
  else
    printf 'SKIP verify: Cloudinary HEAD sample (HEAD_SAMPLE=0)\n'
  fi

  if [ "$fail" -eq 0 ]; then
    printf 'verify: all gates PASS (dry verification, nothing uploaded or deployed)\n'
    return 0
  fi
  printf 'verify: FAILED (dry verification, nothing uploaded or deployed)\n'
  return 1
}

cmd_verify "$@"
