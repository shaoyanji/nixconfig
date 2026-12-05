# pane-redact — exact-value and token-shape redaction for pane capture text.
#
# The capture path (agents-tmux show, pane-watch, pane-poll) exists so an agent
# can read a pane it does not own. A pane that shows decrypted secrets — the
# 2026-12-05 incident, values printed into a transcript — must never propagate
# past these scripts. This library is the one filter every consumer shares.
#
# Usage:
#   . "$(dirname "${BASH_SOURCE[0]}")/lib/pane-redact.sh"   # adjust depth
#   pane_redact_init                                        # once per process
#   printf '%s' "$capture" | pane_redact
#
# Exact values come from sops-decrypted modules/secrets.yaml and
# modules/secrets/*.yaml, leaf strings of 8+ characters, held in memory only —
# never written to disk, never echoed. Bash substring replacement needs no
# regex escaping, so a value containing any byte redacts literally. Token
# shapes (age secret keys, OpenAI, GitHub, Telegram, Slack, JWT) apply even
# when sops is absent or the submodule is not checked out: degradation loses
# the exact values, never the shapes, and warns once on stderr.
#
# tests/pane-redact is the regression fixture.

# shellcheck shell=bash

PANE_REDACT_VALUES=()
PANE_REDACT_READY=0

pane_redact_init() {
  [ "$PANE_REDACT_READY" = 0 ] || return 0
  PANE_REDACT_READY=1

  # [[flake/policies.nix#secrets-path-is-resolved-in-one-place]]: the path is
  # never spelled here — paths.sh owns the resolution order.
  local here dir main
  here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
  # shellcheck disable=SC1091
  . "$here/paths.sh"

  local -a files=()
  local f
  main=$(secret_file 2>/dev/null || true)
  [ -n "$main" ] && files+=("$main")
  dir=$(secrets_dir 2>/dev/null || true)
  if [ -n "$dir" ]; then
    case "$dir" in
      /*) ;;
      *) dir="$(nixconfig_root 2>/dev/null)/$dir" ;;
    esac
    for f in "$dir"/*.yaml; do
      [ -f "$f" ] && files+=("$f")
    done
  fi

  if [ "${#files[@]}" = 0 ]; then
    printf 'pane-redact: no secrets files found — token shapes only\n' >&2
    return 0
  fi
  if ! command -v sops >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    printf 'pane-redact: sops or jq missing — token shapes only\n' >&2
    return 0
  fi

  local b64 loaded=0
  for f in "${files[@]}"; do
    while IFS= read -r b64; do
      [ -n "$b64" ] || continue
      local value
      value=$(printf '%s' "$b64" | base64 -d 2>/dev/null) || continue
      [ -n "$value" ] || continue
      PANE_REDACT_VALUES+=("$value")
      loaded=$((loaded + 1))
    done < <(sops -d --output-type json "$f" 2>/dev/null |
      jq -r '[.. | strings | select(length >= 8)] | unique | .[] | @base64' 2>/dev/null)
  done

  if [ "$loaded" = 0 ]; then
    printf 'pane-redact: no values decrypted — token shapes only\n' >&2
  fi
}

pane_redact() {
  local text value
  text=$(cat)
  for value in "${PANE_REDACT_VALUES[@]}"; do
    text=${text//"$value"/'[REDACTED]'}
  done
  local age_re='AGE-SECRET-KEY-1[A-Z0-9]{58}'  # host-path-ok: a redaction shape matcher, not key material
  printf '%s' "$text" | sed -E \
    -e "s/$age_re/[REDACTED]/g" \
    -e 's/sk-[A-Za-z0-9_-]{20,}/[REDACTED]/g' \
    -e 's/(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}/[REDACTED]/g' \
    -e 's/github_pat_[A-Za-z0-9_]{22,}/[REDACTED]/g' \
    -e 's/\b[0-9]{8,10}:[A-Za-z0-9_-]{35}\b/[REDACTED]/g' \
    -e 's/xox[baprs]-[A-Za-z0-9-]{10,}/[REDACTED]/g' \
    -e 's/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/[REDACTED]/g'
}
