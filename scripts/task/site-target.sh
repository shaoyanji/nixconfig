#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The manifest is overridable so a fixture can name targets of its own, and
# exported because the deploy gate resolves the same target by name from it: one
# manifest per run, or the gate would judge a different surface than the one
# about to be delivered.
MANIFEST="${MANIFEST:-$SCRIPT_DIR/../../taskfiles/site-manifest.json}"
export MANIFEST

usage() {
  cat <<'USAGE'
Usage: site-target.sh <command> [target]
Commands:
  list                 List site targets from manifest
  show [target]        Show target metadata (default target when omitted)
  build [target]       Run build command for target (default target when omitted)
  preview [target]     Build then serve output path locally (default target when omitted)
  deploy [target]      Build then deploy output path (default target when omitted),
                       after site-deploy-check.sh proves the build is this tree's
USAGE
}

error() {
  echo "site-target: $*" >&2
}

require_dependencies() {
  command -v jq >/dev/null
}

default_target() {
  jq -r '.defaultTarget // empty' "$MANIFEST"
}

resolve_target() {
  local maybe_target="${1:-}"
  if [ -n "$maybe_target" ]; then
    printf '%s\n' "$maybe_target"
    return
  fi
  local target
  target="$(default_target)"
  if [ -z "$target" ]; then
    error "Manifest has no defaultTarget"
    exit 1
  fi
  printf '%s\n' "$target"
}

require_target() {
  local target="$1"
  if ! jq -e --arg target "$target" '.targets[$target]' "$MANIFEST" >/dev/null; then
    error "Unknown target '$target'"
    exit 1
  fi
}

target_field() {
  local target="$1"
  local field="$2"
  jq -r --arg target "$target" --arg field "$field" '.targets[$target][$field] // empty' "$MANIFEST"
}

run_build() {
  local target="$1"
  local build_command
  build_command="$(target_field "$target" "buildCommand")"
  if [ -z "$build_command" ]; then
    error "Target '$target' is missing buildCommand"
    exit 1
  fi
  echo "Building target '$target' with: $build_command"
  bash -lc "$build_command"
}

# The preview server, resolved from this flake rather than the host's PATH: one
# Go binary (`.#cli.serve.static-serve`) answers Range, so a <video> in a preview
# can be seeked. `python3 -m http.server` ignores Range and re-sends the whole
# file on every scrub. Built locally only (`--builders ""`), and cached: a
# second preview is a store lookup.
resolve_preview_server() {
  local out
  if ! out="$(cd "$SCRIPT_DIR/../.." && nix build --builders "" --no-link --print-out-paths .?submodules=1#cli.serve.static-serve 2>&1)"; then
    error "could not build .#cli.serve.static-serve:"
    printf '%s\n' "$out" >&2
    return 1
  fi
  printf '%s\n' "$out" | tail -n1
}

run_preview() {
  local target="$1"
  run_build "$target"
  local output_path preview_port preview_bind
  output_path="$(target_field "$target" "outputPath")"
  preview_port="$(target_field "$target" "previewPort")"
  preview_bind="$(target_field "$target" "previewBind")"
  if [ -z "$output_path" ]; then
    error "Target '$target' is missing outputPath"
    exit 1
  fi
  if [ -z "$preview_port" ]; then
    preview_port="8000"
  fi
  if [ -z "$preview_bind" ]; then
    preview_bind="127.0.0.1"
  fi
  local server
  server="$(resolve_preview_server)" || exit 1
  echo "Previewing '$target' from '$output_path' at http://$preview_bind:$preview_port"
  exec "$server/bin/static-serve" -dir "$output_path" -addr "$preview_bind:$preview_port"
}

run_deploy() {
  local target="$1"
  run_build "$target"
  local output_path deploy_method deploy_target
  output_path="$(target_field "$target" "outputPath")"
  deploy_method="$(target_field "$target" "deployMethod")"
  deploy_target="$(target_field "$target" "deployTarget")"
  if [ -z "$output_path" ]; then
    error "Target '$target' is missing outputPath"
    exit 1
  fi
  if [ -z "$deploy_method" ]; then
    error "Target '$target' is missing deployMethod"
    exit 1
  fi
  if [ -z "$deploy_target" ]; then
    error "Target '$target' is missing deployTarget"
    exit 1
  fi

  # Every method below hands a directory to a remote, and the failure is the same
  # in all four: a build that is not this tree's leaves the machine looking current
  # forever. `pages-deploy.sh` runs this check too, for its direct callers; the exit
  # code is kept (1 unbuilt, 2 cannot tell) so a script reading it can tell the two
  # apart.
  local gate=0
  TARGET="$target" bash "$SCRIPT_DIR/site-deploy-check.sh" || gate=$?
  if [ "$gate" -ne 0 ]; then
    error "refusing to deploy '$target' — the surface is not this tree's build"
    exit "$gate"
  fi

  case "$deploy_method" in
    rsync)
      echo "Deploying '$target' with rsync to '$deploy_target' from '$output_path/'"
      rsync -av --delete "$output_path"/ "$deploy_target"
      ;;
    symlink)
      # Delivery, not a build: point a stable path at the store path so the
      # served tree can change without the host closure changing. `mv -T` is the
      # atomic rename -- `ln -sfn` over an existing directory would nest a link
      # inside it instead of replacing it.
      echo "Publishing '$target': $(readlink -f "$output_path") -> $deploy_target"
      mkdir -p "$(dirname "$deploy_target")"
      ln -sfnT "$(readlink -f "$output_path")" "$deploy_target.tmp"
      mv -T "$deploy_target.tmp" "$deploy_target"
      echo "Serving $(readlink -f "$deploy_target")"
      ;;
    neocities)
      echo "Deploying '$target' to Neocities site '$deploy_target' from '$output_path/'"
      bash "$SCRIPT_DIR/neocities-push.sh" "$output_path"
      ;;
    pages)
      # A Pages project is its own target: `deployTarget` is the project name, and
      # the branch is production unless PAGES_BRANCH says otherwise. pages-deploy.sh
      # waits for the deployment to actually answer, so exit 0 means served.
      echo "Deploying '$target' to Cloudflare Pages project '$deploy_target' from '$output_path/'"
      bash "$SCRIPT_DIR/pages-deploy.sh" "$output_path" \
        --project-name="$deploy_target" --branch="${PAGES_BRANCH:-main}"
      ;;
    *)
      error "Unsupported deployMethod '$deploy_method' for target '$target'"
      exit 1
      ;;
  esac
}

show_target() {
  local target="$1"
  local kind description build_command output_path deploy_method deploy_target preview_port preview_bind
  kind="$(target_field "$target" "kind")"
  description="$(target_field "$target" "description")"
  build_command="$(target_field "$target" "buildCommand")"
  output_path="$(target_field "$target" "outputPath")"
  deploy_method="$(target_field "$target" "deployMethod")"
  deploy_target="$(target_field "$target" "deployTarget")"
  preview_port="$(target_field "$target" "previewPort")"
  preview_bind="$(target_field "$target" "previewBind")"

  echo "Target: $target"
  echo "  Kind: ${kind:-"(none)"}"
  echo "  Description: ${description:-"(none)"}"
  echo "  Build command: ${build_command:-"(none)"}"
  echo "  Output path: ${output_path:-"(none)"}"
  echo "  Deploy method: ${deploy_method:-"(none)"}"
  echo "  Deploy target: ${deploy_target:-"(none)"}"
  echo "  Preview bind: ${preview_bind:-"127.0.0.1"}"
  echo "  Preview port: ${preview_port:-"8000"}"
}

if [ $# -lt 1 ]; then
  usage
  exit 1
fi

require_dependencies
if [ ! -f "$MANIFEST" ]; then
  error "Manifest not found at $MANIFEST"
  exit 1
fi
jq -e '.targets | type == "object"' "$MANIFEST" >/dev/null

cmd="$1"
shift

case "$cmd" in
  list)
    default="$(default_target)"
    jq -r '.targets | to_entries[] | [.key, (.value.kind // "(none)"), (.value.description // "(none)")] | @tsv' "$MANIFEST" \
      | sort \
      | while IFS=$'\t' read -r target kind description; do
        if [ "$target" = "$default" ]; then
          printf '* %-16s kind=%-12s %s\n' "$target" "$kind" "$description"
        else
          printf '  %-16s kind=%-12s %s\n' "$target" "$kind" "$description"
        fi
      done
    ;;
  show)
    target="$(resolve_target "${1:-}")"
    require_target "$target"
    show_target "$target"
    ;;
  build)
    target="$(resolve_target "${1:-}")"
    require_target "$target"
    run_build "$target"
    ;;
  preview)
    target="$(resolve_target "${1:-}")"
    require_target "$target"
    run_preview "$target"
    ;;
  deploy)
    target="$(resolve_target "${1:-}")"
    require_target "$target"
    run_deploy "$target"
    ;;
  *)
    error "Unknown command '$cmd'"
    usage
    exit 1
    ;;
esac
