#!/usr/bin/env bash
# verify-done.sh — permanent verification gate. Blocks task completion until
# every REQUIREMENTS LOCK item is independently verified against reality.
#
# Usage: verify-done.sh <brief-file> <check-dir> [manifest-path-or-dir]
#
# The brief file must contain a REQUIREMENTS LOCK section, for example:
#
#   REQUIREMENTS LOCK:
#   - count: 40
#   - naming: frieren-wallpaper-61.png through frieren-wallpaper-100.png
#   - style: realistic/photorealistic
#   - subject: Frieren (elf mage)
#   - publish: yes
#
# Supported naming forms:
#   - range:  <prefix>-<FIRST>.<ext> through <prefix>-<LAST>.<ext>   (inclusive)
#   - glob:   <prefix>-N.<ext>        (N becomes a wildcard)
#   - exact:  <one-file-name>
#
# Locked items (count, naming, publish) are verified automatically and block
# completion. Advisory items (style, subject, ...) need an explicit human
# confirmation: interactive prompt, or CONFIRM_ADVISORIES=yes for a non-TTY
# caller that has itself checked the artifacts visually. A non-TTY caller with
# no CONFIRM_ADVISORIES fails the gate — silence never passes.
#
# Exit 0 = all locked items pass + advisories confirmed (task may be called done)
# Exit 1 = any item fails — do NOT declare done
# Exit 2 = bad usage / no lock section
set -uo pipefail

brief="${1:-}"
dir="${2:-}"
manifest_arg="${3:-}"

usage() {
  echo "verify-done: usage: $0 <brief-file> <check-dir> [manifest-path-or-dir]" >&2
  exit 2
}

[ -n "$brief" ] && [ -f "$brief" ] || usage
[ -n "$dir" ] && [ -d "$dir" ] || {
  echo "verify-done: check-dir '$dir' not found" >&2
  exit 2
}

fail=0

# --- Extract REQUIREMENTS LOCK section (until the first blank line or EOF) ---
lock_section=$(awk '
  /^[[:space:]]*REQUIREMENTS LOCK/ { s=1 }
  s {
    if ($0 ~ /^[[:space:]]*$/ ) exit
    print
  }
' "$brief")
if [ -z "$lock_section" ]; then
  echo "verify-done: FATAL — no REQUIREMENTS LOCK section in $brief" >&2
  echo "verify-done: Refusing to proceed without a lock." >&2
  exit 2
fi

# lock_get <key> — value of "- key: value" inside the lock section
lock_get() {
  printf '%s\n' "$lock_section" \
    | grep -i -m1 -E "^[[:space:]]*[-*]?[[:space:]]*$1:" \
    | sed -E "s/^[^:]*:[[:space:]]*//" \
    | sed -E 's/[[:space:]]+$//; s/\.+$//' || true
}

echo "=== verify-done gate ==="
echo "Brief: $brief"
echo "Dir:   $dir"
echo ""

# --- Naming -> expected file list -------------------------------------------
EXPECTED=()
pattern_kind="none"
pattern=""
naming_val=$(lock_get naming)
if [ -n "$naming_val" ]; then
  # Strip a trailing parenthetical note such as "(N = image number)"
  naming_val=$(printf '%s' "$naming_val" | sed -E 's/[[:space:]]*\([^)]*\)[[:space:]]*$//')
  if printf '%s' "$naming_val" | grep -qiE '^[^[:space:]]+-[0-9]+\.[A-Za-z0-9]+[[:space:]]+through[[:space:]]+[^[:space:]]+-[0-9]+\.[A-Za-z0-9]+$'; then
    pattern_kind="range"
    left=$(printf '%s' "$naming_val" | sed -E 's/[[:space:]]+through.*$//')
    right=$(printf '%s' "$naming_val" | sed -E 's/^.*[[:space:]]+through[[:space:]]+//')
    first_num=$(printf '%s' "$left" | sed -E 's/^.*-([0-9]+)\.[A-Za-z0-9]+$/\1/')
    last_num=$(printf '%s' "$right" | sed -E 's/^.*-([0-9]+)\.[A-Za-z0-9]+$/\1/')
    ext="${left##*.}"
    prefix="${left%-"$first_num"."$ext"}"
    for ((i = first_num; i <= last_num; i++)); do
      EXPECTED+=("${prefix}-${i}.${ext}")
    done
  elif printf '%s' "$naming_val" | grep -q 'N'; then
    pattern_kind="glob"
    pattern="${naming_val//N/*}"
  else
    pattern_kind="plain"
    EXPECTED+=("$naming_val")
  fi
fi

existing_expected() {
  local n=0 f
  for f in "${EXPECTED[@]}"; do
    [ -f "$dir/$f" ] && n=$((n + 1))
  done
  echo "$n"
}

glob_matches() {
  local n=0 f old
  old=$(shopt -p nullglob || true)
  shopt -s nullglob
  for f in "$dir"/$pattern; do
    [ -f "$f" ] && n=$((n + 1))
  done
  eval "$old" 2>/dev/null || true
  echo "$n"
}

# --- Locked item: count ---
count_val=$(lock_get count)
if [ -n "$count_val" ]; then
  wanted=$(printf '%s' "$count_val" | grep -oE '^[0-9]+' || true)
  if [ -z "$wanted" ]; then
    echo "FAIL count: could not parse a number from '$count_val'"
    fail=1
  else
    case "$pattern_kind" in
      range|plain)
        actual=$(existing_expected)
        ;;
      glob)
        actual=$(glob_matches)
        ;;
      *)
        actual=$(find "$dir" -maxdepth 1 -type f | wc -l | tr -d ' ')
        ;;
    esac
    if [ "$actual" = "$wanted" ]; then
      echo "PASS count: $actual == $wanted"
    else
      echo "FAIL count: $actual != $wanted (wanted $wanted)"
      if [ "${#EXPECTED[@]}" -gt 0 ]; then
        missing=""
        for f in "${EXPECTED[@]}"; do
          [ -f "$dir/$f" ] || missing="$missing $f"
        done
        [ -n "$missing" ] && echo "  missing:$missing"
      fi
      fail=1
    fi
  fi
fi

# --- Locked item: naming (only when count is absent) ---
if [ -z "$count_val" ] && [ "$pattern_kind" != "none" ]; then
  case "$pattern_kind" in
    range|plain)
      actual=$(existing_expected)
      total=${#EXPECTED[@]}
      if [ "$actual" = "$total" ] && [ "$total" -gt 0 ]; then
        echo "PASS naming: all $total expected files exist"
      else
        echo "FAIL naming: $actual of $total expected files exist"
        fail=1
      fi
      ;;
    glob)
      matches=$(glob_matches)
      if [ "$matches" -gt 0 ]; then
        echo "PASS naming: $matches files match '$pattern'"
      else
        echo "FAIL naming: 0 files match '$pattern'"
        fail=1
      fi
      ;;
  esac
fi

# --- Locked item: publish (manifest rows + HTTP 200) ---
find_manifest() {
  local c
  local -a cands=()
  if [ -n "$manifest_arg" ]; then
    cands+=("$manifest_arg" "$manifest_arg/manifest.json")
  fi
  if [ -n "${IMAGES_ROOT:-}" ]; then
    cands+=("$IMAGES_ROOT/published/manifest.json")
  fi
  cands+=(
    "$dir/manifest.json"
    "$dir/published/manifest.json"
    "$(dirname "$dir")/published/manifest.json"
    "$(dirname "$dir")/manifest.json"
    "/Volumes/data/pics/generated/published/manifest.json"
  )
  for c in "${cands[@]}"; do
    if [ -f "$c" ]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

publish_val=$(lock_get publish | tr '[:upper:]' '[:lower:]')
if [ "$publish_val" = "yes" ]; then
  if manifest_path=$(find_manifest); then
    echo "PASS manifest: $manifest_path"
  else
    echo "FAIL publish: no manifest.json found (looked next to dir, in IMAGES_ROOT, and at /Volumes/data/pics/generated/published/manifest.json)"
    fail=1
    manifest_path=""
  fi

  if [ -n "${manifest_path:-}" ]; then
    names=()
    if [ "${#EXPECTED[@]}" -gt 0 ]; then
      names=("${EXPECTED[@]}")
    elif [ "$pattern_kind" = "glob" ]; then
      old=$(shopt -p nullglob || true)
      shopt -s nullglob
      for f in "$dir"/$pattern; do
        [ -f "$f" ] && names+=("$(basename "$f")")
      done
      eval "$old" 2>/dev/null || true
    fi
    if [ "${#names[@]}" -eq 0 ]; then
      echo "FAIL publish: no naming pattern (or no matching files) to look up in the manifest"
      fail=1
    else
      missing=""
      no_url=""
      failing=""
      checked=0
      for n in "${names[@]}"; do
        url=$(jq -r --arg n "$n" '
          .assets[]
          | select((.name // "") == $n or (.url // "") | endswith("/" + $n))
          | .url' "$manifest_path" 2>/dev/null | head -1)
        if [ -z "$url" ]; then
          if jq -e --arg n "$n" '.assets[] | select((.name // "") == $n)' "$manifest_path" >/dev/null 2>&1; then
            no_url="$no_url $n"
          else
            missing="$missing $n"
          fi
          continue
        fi
        if [ "${SKIP_HTTP:-0}" = "1" ]; then
          checked=$((checked + 1))
          continue
        fi
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$url" 2>/dev/null || echo "000")
        if [ "$code" = "200" ]; then
          checked=$((checked + 1))
        else
          failing="$failing\n  $n -> HTTP $code ($url)"
        fi
      done
      if [ -z "$missing$no_url$failing" ]; then
        if [ "${SKIP_HTTP:-0}" = "1" ]; then
          echo "PASS publish: all ${#names[@]} manifest rows present (HTTP check SKIPPED by SKIP_HTTP=1)"
        else
          echo "PASS publish: all ${#names[@]} manifest rows present, all return HTTP 200"
        fi
      else
        echo "FAIL publish: checked $checked of ${#names[@]} rows"
        [ -n "$missing" ] && echo "  missing from manifest:$missing"
        [ -n "$no_url" ] && echo "  manifest rows without a url:$no_url"
        [ -n "$failing" ] && printf '  broken URLs:%b\n' "$failing"
        fail=1
      fi
    fi
  fi
elif [ -n "$publish_val" ] && [ "$publish_val" != "no" ]; then
  echo "FAIL publish: unrecognized value '$publish_val' (expected yes/no)"
  fail=1
fi

# --- Advisory items (style, subject, size, ...) ---
advisories=""
for kw in style subject size; do
  value=$(lock_get "$kw")
  if [ -n "$value" ]; then
    echo "ADVISORY $kw: $value"
    advisories="${advisories}${kw}=${value}"$'\n'
  fi
done

if [ -n "$advisories" ]; then
  echo ""
  echo "Confirmation required for advisory items:"
  printf '%s' "$advisories"
  if [ -t 0 ]; then
    read -r -p "Confirm all advisory items match reality? (yes/no): " confirm
  else
    confirm="${CONFIRM_ADVISORIES:-}"
    echo "(non-interactive: reading CONFIRM_ADVISORIES='${confirm:-<unset>}')"
  fi
  if [ "$confirm" != "yes" ]; then
    echo "FAIL: advisory items not confirmed — inspect the artifacts, then re-run with CONFIRM_ADVISORIES=yes"
    fail=1
  fi
fi

echo ""
if [ "$fail" -eq 0 ]; then
  echo "verify-done: ALL LOCKED ITEMS PASS — task may be declared done"
  exit 0
else
  echo "verify-done: LOCK FAILED — do NOT declare done"
  exit 1
fi
