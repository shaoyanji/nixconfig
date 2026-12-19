#!/usr/bin/env bash
# brief-lock-check.sh — verify a brief and/or agent output against a REQUIREMENTS LOCK.
#
# Usage:
#   brief-lock-check.sh <brief-file> <check-dir> [manifest-path-or-dir]
#       Check the artifacts in check-dir against the brief's REQUIREMENTS LOCK.
#   brief-lock-check.sh --preflight <brief-file> [<brief-file> ...]
#       Gate BEFORE the briefs are sent: every brief must have a complete
#       REQUIREMENTS LOCK (count, naming, style, subject, publish), and the
#       numeric naming ranges of all given briefs must not overlap.
#
# Lock items recognized:
#   count: N          -> exactly N files matching the name pattern
#   naming: pat       -> range "<a>-61.ext through <a>-100.ext", glob "<a>-N.ext", or exact name
#   publish: yes/no   -> when yes, a manifest must exist and hold a row per file
#   style: keyword    -> advisory (human confirms visually)
#   subject: keyword  -> advisory (human confirms visually)
#
# Exit 0 if all checks pass, 1 if any fail, 2 on usage error.
set -uo pipefail

usage() {
  echo "brief-lock-check: usage: $0 <brief-file> <check-dir> [manifest-path-or-dir]" >&2
  echo "brief-lock-check: usage: $0 --preflight <brief-file> [<brief-file> ...]" >&2
  exit 2
}

extract_lock() {
  awk '
    /^[[:space:]]*REQUIREMENTS LOCK/ { s=1 }
    s {
      if ($0 ~ /^[[:space:]]*$/) exit
      print
    }
  ' "$1"
}

lock_get() { # lock_get <lock-text> <key>
  printf '%s\n' "$1" \
    | grep -i -m1 -E "^[[:space:]]*[-*]?[[:space:]]*$2:" \
    | sed -E "s/^[^:]*:[[:space:]]*//" \
    | sed -E 's/[[:space:]]+$//; s/\.+$//' || true
}

# Fill EXPECTED / PATTERN_KIND / PATTERN from a naming value.
parse_naming() { # parse_naming <naming-value>
  EXPECTED=()
  PATTERN_KIND="none"
  PATTERN=""
  local val="$1"
  [ -z "$val" ] && return 0
  val=$(printf '%s' "$val" | sed -E 's/[[:space:]]*\([^)]*\)[[:space:]]*$//')
  if printf '%s' "$val" | grep -qiE '^[^[:space:]]+-[0-9]+\.[A-Za-z0-9]+[[:space:]]+through[[:space:]]+[^[:space:]]+-[0-9]+\.[A-Za-z0-9]+$'; then
    PATTERN_KIND="range"
    local left right first last ext prefix
    left=$(printf '%s' "$val" | sed -E 's/[[:space:]]+through.*$//')
    right=$(printf '%s' "$val" | sed -E 's/^.*[[:space:]]+through[[:space:]]+//')
    first=$(printf '%s' "$left" | sed -E 's/^.*-([0-9]+)\.[A-Za-z0-9]+$/\1/')
    last=$(printf '%s' "$right" | sed -E 's/^.*-([0-9]+)\.[A-Za-z0-9]+$/\1/')
    ext="${left##*.}"
    prefix="${left%-"$first"."$ext"}"
    local i
    for ((i = first; i <= last; i++)); do
      EXPECTED+=("${prefix}-${i}.${ext}")
    done
  elif printf '%s' "$val" | grep -q 'N'; then
    PATTERN_KIND="glob"
    PATTERN="${val//N/*}"
  else
    PATTERN_KIND="plain"
    EXPECTED+=("$val")
  fi
}

glob_matches() { # glob_matches <dir> <pattern>
  local n=0 f old
  old=$(shopt -p nullglob || true)
  shopt -s nullglob
  for f in "$1"/$2; do
    [ -f "$f" ] && n=$((n + 1))
  done
  eval "$old" 2>/dev/null || true
  echo "$n"
}

find_manifest() { # find_manifest <dir> [manifest-arg]
  local dir="$1" marg="${2:-}" c
  local -a cands=()
  if [ -n "$marg" ]; then
    cands+=("$marg" "$marg/manifest.json")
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

# --- Preflight mode: lock completeness + range overlap across briefs ---
if [ "${1:-}" = "--preflight" ]; then
  shift
  [ "$#" -ge 1 ] || usage
  fail=0
  declare -a sheet=()   # "first last brief"
  for b in "$@"; do
    if [ ! -f "$b" ]; then
      echo "FAIL $b: file not found"
      fail=1
      continue
    fi
    lock=$(extract_lock "$b")
    if [ -z "$lock" ]; then
      echo "FAIL $b: no REQUIREMENTS LOCK section"
      fail=1
      continue
    fi
    bad=""
    for k in count naming style subject publish; do
      v=$(lock_get "$lock" "$k")
      [ -z "$v" ] && bad="$bad $k"
    done
    if [ -n "$bad" ]; then
      echo "FAIL $b: REQUIREMENTS LOCK is missing:$bad"
      fail=1
      continue
    fi
    parse_naming "$(lock_get "$lock" naming)"
    first=""
    last=""
    for f in "${EXPECTED[@]:-}"; do
      num=$(printf '%s' "$f" | sed -E 's/^.*-([0-9]+)\.[A-Za-z0-9]+$/\1/')
      [ -z "$first" ] && first="$num"
      last="$num"
    done
    if [ -n "$first" ]; then
      sheet+=("$first|$last|$b")
    else
      echo "WARN $b: naming '$PATTERN_KIND' has no numeric range (overlap check skipped)"
    fi
    echo "PASS $b: lock complete (count=$(lock_get "$lock" count), naming: $(lock_get "$lock" naming), publish=$(lock_get "$lock" publish))"
  done
  # Overlap check: sort ranges by first number, then compare each with the one before it
  if [ "${#sheet[@]}" -gt 1 ]; then
    declare -a ranges=()
    while IFS= read -r row; do
      ranges+=("$row")
    done < <(printf '%s\n' "${sheet[@]}" | sort -t'|' -k1,1n)
    for ((i = 1; i < ${#ranges[@]}; i++)); do
      IFS='|' read -r p_first p_last p_brief <<< "${ranges[$((i - 1))]}"
      IFS='|' read -r c_first c_last c_brief <<< "${ranges[$i]}"
      if [ "$c_first" -le "$p_last" ]; then
        echo "FAIL overlap: $p_brief ($p_first..$p_last) overlaps $c_brief ($c_first..$c_last)"
        fail=1
      fi
    done
  fi
  if [ "$fail" -eq 0 ]; then
    echo "brief-lock-check preflight: ALL BRIEFS PASS (locks complete, ranges disjoint)"
    exit 0
  else
    echo "brief-lock-check preflight: FAILED — do NOT send these briefs"
    exit 1
  fi
fi

brief="${1:-}"
dir="${2:-}"
manifest_arg="${3:-}"

if [ -z "$brief" ] || [ ! -f "$brief" ]; then
  usage
fi
if [ -z "$dir" ] || [ ! -d "$dir" ]; then
  echo "brief-lock-check: check-dir '$dir' not found" >&2
  exit 2
fi

fail=0
lock_section=$(extract_lock "$brief")
if [ -z "$lock_section" ]; then
  echo "brief-lock-check: FATAL — no REQUIREMENTS LOCK section in $brief" >&2
  exit 1
fi

count_line=$(lock_get "$lock_section" count)
naming_line=$(lock_get "$lock_section" naming)
parse_naming "$naming_line"
pattern="$PATTERN"

# Parse count
if [ -n "$count_line" ]; then
  wanted=$(printf '%s' "$count_line" | grep -oE '^[0-9]+' || true)
  if [ -z "$wanted" ]; then
    echo "FAIL count: could not parse a number from '$count_line'"
    fail=1
  else
    case "$PATTERN_KIND" in
      range|plain)
        actual=0
        for f in "${EXPECTED[@]}"; do
          [ -f "$dir/$f" ] && actual=$((actual + 1))
        done
        ;;
      glob)
        actual=$(glob_matches "$dir" "$pattern")
        ;;
      *)
        actual=$(find "$dir" -maxdepth 1 -type f | wc -l | tr -d ' ')
        ;;
    esac
    if [ "$actual" = "$wanted" ]; then
      echo "PASS count: $actual == $wanted"
    else
      echo "FAIL count: $actual != $wanted (wanted $wanted)"
      fail=1
    fi
  fi
fi

# Naming (only when count is absent)
if [ -z "$count_line" ] && [ "$PATTERN_KIND" != "none" ]; then
  case "$PATTERN_KIND" in
    range|plain)
      actual=0
      for f in "${EXPECTED[@]}"; do
        [ -f "$dir/$f" ] && actual=$((actual + 1))
      done
      if [ "$actual" = "${#EXPECTED[@]}" ] && [ "${#EXPECTED[@]}" -gt 0 ]; then
        echo "PASS naming: all ${#EXPECTED[@]} expected files exist"
      else
        echo "FAIL naming: $actual of ${#EXPECTED[@]} expected files exist"
        fail=1
      fi
      ;;
    glob)
      matches=$(glob_matches "$dir" "$pattern")
      if [ "$matches" -gt 0 ]; then
        echo "PASS naming: $matches files match '$pattern'"
      else
        echo "FAIL naming: 0 files match '$pattern'"
        fail=1
      fi
      ;;
  esac
fi

# Publish: manifest rows (presence only; verify-done.sh adds the HTTP 200 check)
publish_val=$(lock_get "$lock_section" publish | tr '[:upper:]' '[:lower:]')
if [ "$publish_val" = "yes" ]; then
  if manifest_path=$(find_manifest "$dir" "$manifest_arg"); then
    missing=""
    total=0
    for f in "${EXPECTED[@]:-}"; do
      [ -z "$f" ] && continue
      total=$((total + 1))
      if ! jq -e --arg n "$f" '.assets[] | select((.name // "") == $n or (.url // "") | endswith("/" + $n))' "$manifest_path" >/dev/null 2>&1; then
        missing="$missing $f"
      fi
    done
    if [ "$total" -eq 0 ]; then
      echo "WARN publish: no expected file names to look up (naming kind '$PATTERN_KIND')"
    elif [ -z "$missing" ]; then
      echo "PASS publish: $total rows present in $manifest_path"
    else
      echo "FAIL publish: missing from manifest:$missing"
      fail=1
    fi
  else
    echo "FAIL publish: manifest.json not found"
    fail=1
  fi
fi

# Advisory items (human must confirm)
for kw in style subject; do
  line=$(lock_get "$lock_section" "$kw")
  if [ -n "$line" ]; then
    echo "ADVISORY $kw: $line — confirm visually"
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "brief-lock-check: ALL LOCKED ITEMS PASS"
  exit 0
else
  echo "brief-lock-check: LOCK FAILED — do not declare done"
  exit 1
fi
