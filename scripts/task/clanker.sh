#!/usr/bin/env bash
# clanker as an extension of the fleet: Nix on the box, jobs that outlive the
# API call that started them, and results that come back through InstaBox's file
# endpoint. Job control and file transport use the HTTP API, so ssh is only the
# optional interactive/forwarding path. Procedure: .agents/skills/instabox.
#
# The box gives 4 vCPU and 8 GiB for at most 120 minutes per run and suspends
# after 30 idle ones, so a job is written to be resumable from its log and is
# never assumed to finish.
#
# Exit: 0 ok · 1 refused/failed · 2 usage · `wait` and `--wait` return the job's status.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$here" rev-parse --show-toplevel 2>/dev/null)" || true
[ -n "$ROOT" ] || ROOT="$(cd "$here/../.." && pwd)"

BOX="${CLANKER_NAME:-clanker}"
JOBS=/data/jobs
DOCKER_OVERLAY="${CLANKER_DOCKER_OVERLAY:-/data/nix-overlay}"
DOCKER_IMAGE="${CLANKER_DOCKER_IMAGE:-alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab}"
CONTAINER_RUNNER=/data/clanker-container.sh
SOUT="${CLANKER_OUT_ROOT:-$ROOT/.clanker-out}"

die() {
  echo "clanker: $*" >&2
  exit 1
}

usage() {
  cat >&2 <<'EOF'
usage: clanker.sh <command> [args]

  up                     install Nix (single-user) if missing, write nix.conf, make job dirs
  status                 box, nix, disk and job state
  jobs                   every job on the box
  job -- <cmd>           start a detached job, print its id
  logs <id> [lines]      tail a job's log
  wait <id> [seconds]    poll until the job exits, return its status
  result <id> [path]     tar a job's out/ (or an absolute path) back here
  cancel <id>            kill a job's process group
  run -- <cmd>           send the tree, run a command in that checkout on the box
  nix <attr> [--wait]    send the tree, `nix build .#<attr>` on the box, print the path
  closure <attr>         build on the box, export its closure, import it into this store
  go <pkg> [--wait]      send the tree, `go build` on the box, fetch the binary
  profile [--wait]       send the tree, build and activate homeConfigurations.clanker
  devshell <path[#shell]> [cmd]  send the tree, run a command inside that devShell
  browser <script> [--wait]    run one agent-browser session script in the overlay container
  serve <name> <port> <cmd>   run a service in a detached tmux session on the box
  services               which tmux services are up, and on which port
  clean-overlay --yes      delete the reproducible /data/nix-overlay build cache
  stop-serve <name>      end one service's session
  forward <port> [remote]  foreground loopback forward to a service (no publish)
EOF
  exit 2
}

# One command string per call: ssh joins its arguments with spaces, so a command
# that needs its own quoting travels as a single argument.
box() {
  bash "$here/instabox.sh" ssh "$BOX" "$1"
}

# The API exec path: no token, no known_hosts, text back. Cheap enough to poll.
api_exec() {
  bash "$here/instabox.sh" exec "$BOX" "$1" 2>&1
}

api_put() {
  bash "$here/instabox.sh" put "$BOX" "$1" "$2" "${3:-}" >/dev/null
}

api_get() {
  bash "$here/instabox.sh" get-file "$BOX" "$1" "$2" >/dev/null
}

shq() {
  printf '%q' "$1"
}

ensure_docker_overlay() {
  local free_kb min_free_kb
  min_free_kb="${CLANKER_MIN_FREE_KB:-1048576}"
  free_kb="$(api_exec "df -Pk /data | awk 'NR==2 {print \$4}'" | tr -d '\r' | awk 'NF' | tail -1)"
  case "$free_kb" in
    ''|*[!0-9]*) echo 'clanker: could not measure /data free space' >&2; return 1 ;;
  esac
  if [ "$free_kb" -lt "$min_free_kb" ]; then
    echo "clanker: /data has ${free_kb}KiB free; need at least ${min_free_kb}KiB for overlay work" >&2
    return 1
  fi
  INSTABOX_EXEC_TIMEOUT=120 api_exec "mkdir -p $DOCKER_OVERLAY/upper $DOCKER_OVERLAY/work" >/dev/null &&
    api_put "$here/clanker-container.sh" "$CONTAINER_RUNNER" 0755
}

start_container_job() {
  local id="$1" inner="$2"
  start_job "$id" "bash $CONTAINER_RUNNER $(shq "$JOBS/$id") $(shq "/data/src/$id") $(shq "$DOCKER_OVERLAY") $(shq "$DOCKER_IMAGE") $(shq "$inner")"
}

docker_nix_bin() {
  api_exec 'readlink -f "$HOME/.nix-profile/bin/nix"' | tr -d '\r' | awk 'NF' | tail -1
}

llm_agents_browser_ref() {
  local rev
  rev="$(jq -r '.nodes["llm-agents"].locked.rev // empty' "$ROOT/flake.lock")"
  case "$rev" in
    ????????????????????????????????????????) ;;
    *) die 'flake.lock does not pin llm-agents to a git revision' ;;
  esac
  printf 'github:numtide/llm-agents.nix/%s#agent-browser' "$rev"
}

new_id() {
  printf '%s-%s' "$(date -u +%Y%m%dT%H%M%S)" "$(head -c 3 /dev/urandom | od -An -tx1 | tr -d ' \n')"
}

require_id() {
  [ -n "${1:-}" ] || usage
  case "$1" in
    *[!A-Za-z0-9-]*) die "not a job id: $1" ;;
  esac
}

# The wrapper writes `exit` last, so its absence *is* "running" — no pid file to
# go stale when the box suspends under the job.
WRAP='#!/usr/bin/env bash
set -u
dir="$1"
cd "$dir" || exit 1
bash "$dir/cmd.sh" > "$dir/log" 2>&1
printf "%s\n" "$?" > "$dir/exit.tmp"
mv "$dir/exit.tmp" "$dir/exit"
'

start_job() {
  local id="$1" cmd="$2"
  local tmpdir rc=0
  tmpdir="$(mktemp -d)"
  printf '%s' "$cmd" >"$tmpdir/cmd.sh"
  printf '%s' "$WRAP" >"$tmpdir/wrap.sh"
  api_put "$tmpdir/cmd.sh" "$JOBS/$id/cmd.sh" &&
    api_put "$tmpdir/wrap.sh" "$JOBS/$id/wrap.sh" &&
    api_exec "mkdir -p $JOBS/$id; chmod 700 $JOBS/$id $JOBS/$id/cmd.sh $JOBS/$id/wrap.sh; setsid nohup $JOBS/$id/wrap.sh $JOBS/$id </dev/null >/dev/null 2>&1 & sleep 1; echo started $id" >/dev/null ||
    rc=$?
  rm -f "$tmpdir/cmd.sh" "$tmpdir/wrap.sh"
  rmdir "$tmpdir"
  return "$rc"
}

push_tree() {
  local id="$1"
  local src="/data/src/$id" archive="$JOBS/$id.tree.tgz"
  local stage tmp rc=0 path commit
  # src trees are reproducible git archives, one per job, and nothing ever
  # deleted them: 71 exited jobs held 1.7 GiB of /data on 2026-11-28 and a
  # closure build starved at 456 MiB free. Prune the trees of jobs that have
  # an exit file before pushing a new one; a running job keeps its checkout.
  api_exec 'for s in /data/src/*/; do
  sid=$(basename "$s")
  case "$sid" in '"$id"') continue ;; esac
  if [ -f "/data/jobs/$sid/exit" ]; then
    rm -rf "$s"
    rm -rf "/data/jobs/$sid/out" "/data/jobs/$sid/home" "/data/jobs/$sid/xdg-cache" "/data/jobs/$sid/tmp" "/data/jobs/$sid/build"
    rm -f "/data/jobs/$sid"/*.tgz "/data/jobs/$sid/closure.nar.gz"
  fi
done' >/dev/null 2>&1 || true
  stage="$(mktemp -d)"
  tmp="$(mktemp)"
  (
    cd "$ROOT"
    git archive --format=tar HEAD | tar -xf - -C "$stage"
    while read -r _ path; do
      [ -n "$path" ] || continue
      commit="$(git ls-tree HEAD "$path" | awk '$2 == "commit" {print $3; exit}')"
      [ -n "$commit" ] || die "submodule $path has no gitlink in HEAD"
      git -C "$ROOT/$path" archive --prefix="$path/" "$commit" 2>/dev/null | tar -xf - -C "$stage" ||
        die "submodule $path is not initialized at $commit"
    done < <(git config --file .gitmodules --get-regexp path 2>/dev/null || true)
    tar -czf "$tmp" -C "$stage" .
  ) || rc=$?
  if [ "$rc" -eq 0 ]; then
    api_put "$tmp" "$archive" &&
      api_exec "mkdir -p $(shq "$src") && tar -xzf $(shq "$archive") -C $(shq "$src") && rm -f $(shq "$archive")" >/dev/null ||
      rc=$?
  fi
  rm -rf "$stage"
  rm -f "$tmp"
  return "$rc"
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  ssh)
    # One command, ssh-joined; the kernel is the box's, not this script's.
    box "$*"
    ;;
  up)
    api_exec 'set -eu
export PATH="$HOME/.nix-profile/bin:$PATH"
if ! command -v nix >/dev/null 2>&1; then
  echo "installing nix (single-user, no daemon) ..."
  curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install.sh
  sh /tmp/nix-install.sh --no-daemon >/tmp/nix-install.log 2>&1 || { tail -20 /tmp/nix-install.log; exit 1; }
fi
mkdir -p "$HOME/.config/nix" /data/jobs /data/src /data/out /data/nix-overlay/upper /data/nix-overlay/work
cat > "$HOME/.config/nix/nix.conf" <<CONF
experimental-features = nix-command flakes pipe-operators
substituters = https://shaoyanji.cachix.org https://nix-cache-edge.jisifu.workers.dev https://cache.nixos.org
trusted-public-keys = shaoyanji.cachix.org-1:3XUZGFcaq5bXFKwtCR+POG81Hh6WfTqf50Bmz4VHpj0= delphi.edge-1:SAQXl68hP2k5mhlWOIXCyQXFD1rVelBB22oTKQkFzwk= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
max-jobs = 4
cores = 1
sandbox = false
auto-optimise-store = true
min-free = 268435456
max-free = 1073741824
CONF
"$HOME/.nix-profile/bin/nix" --version
printf "store_entries: %s\n" "$(find /nix/store -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"'
    ;;
  status)
    api_exec 'echo "== box"; nproc | sed "s/^/cpus: /"
free -g | sed -n 2p | awk "{print \"mem: \" \$2 \"G total, \" \$7 \"G available\"}"
df -h / /data | tail -2
echo "== data disk consumers mib"
du -sm /data/.[!.]* /data/* 2>/dev/null | sort -nr | head -12
echo "== nix"
if [ -x "$HOME/.nix-profile/bin/nix" ]; then
  "$HOME/.nix-profile/bin/nix" --version
  printf "store_entries: %s\n" "$(find /nix/store -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
  printf "overlay_entries: %s\n" "$(find /data/nix-overlay -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
else
  echo "not installed (task instabox:clanker:up)"
fi
echo "== jobs"
for d in $(ls -dt /data/jobs/*/ 2>/dev/null | head -20); do
  [ -d "$d" ] || continue
  id=$(basename "$d")
  if [ -f "$d/exit" ]; then st="exit $(cat "$d/exit")"; else st=running; fi
  printf "%s  %-10s %s\n" "$id" "$st" "$(tail -c 90 "$d/log" 2>/dev/null | tr "\n" " ")"
done'
    ;;
  jobs)
    api_exec 'for d in $(ls -dt /data/jobs/*/ 2>/dev/null | head -50); do
  [ -d "$d" ] || continue
  id=$(basename "$d")
  if [ -f "$d/exit" ]; then st="exit $(cat "$d/exit")"; else st=running; fi
  printf "%s  %-10s %s\n" "$id" "$st" "$(head -c 80 "$d/cmd.sh" 2>/dev/null | tr "\n" " ")"
done'
    ;;
  job)
    [ "${1:-}" = "--" ] && shift
    [ $# -gt 0 ] || usage
    id="$(new_id)"
    start_job "$id" "$*" >/dev/null
    printf '%s\n' "$id"
    ;;
  logs)
    require_id "${1:-}"
    api_exec "tail -n ${2:-40} $JOBS/$1/log 2>/dev/null || echo 'no log yet'"
    ;;
  wait)
    require_id "${1:-}"
    limit="${2:-7200}"
    waited=0
    while :; do
      # The exec API ends its output with a blank line, so `tail -1` alone reads
      # empty and a finished job looks like one in the instant between the file
      # existing and its value arriving — i.e. it never returns (measured
      # 2026-11-07: an exited job reported "still running" for its whole limit).
      state="$(api_exec "cat $JOBS/$1/exit 2>/dev/null || echo running" | tr -d '\r' | awk 'NF' | tail -1)"
      # Empty is not an exit status: it is the instant between the file existing
      # and the wrapper's value arriving.
      if [ -n "$state" ] && [ "$state" != "running" ]; then
        printf 'job %s exited %s\n' "$1" "$state"
        exit "$state"
      fi
      sleep 5
      waited=$((waited + 5))
      [ "$waited" -lt "$limit" ] || die "job $1 still running after ${limit}s"
    done
    ;;
  result)
    require_id "${1:-}"
    src="${2:-$JOBS/$1/out}"
    mkdir -p "$SOUT/$1"
    remote_tgz="$JOBS/$1/result.tgz"
    api_exec "test -e $(shq "$src") || { echo 'no such path on the box' >&2; exit 1; }; tar -C $(shq "$(dirname "$src")") -czf $(shq "$remote_tgz") $(shq "$(basename "$src")")" >/dev/null ||
      die "nothing to fetch from $src"
    api_get "$remote_tgz" "$SOUT/$1.tgz" || die "download failed for $remote_tgz"
    api_exec "rm -f $(shq "$remote_tgz")" >/dev/null 2>&1 || true
    tar -xzf "$SOUT/$1.tgz" -C "$SOUT/$1"
    rm -f "$SOUT/$1.tgz"
    printf 'fetched %s -> %s\n' "$src" "$SOUT/$1/$(basename "$src")"
    ;;
  cancel)
    require_id "${1:-}"
    api_exec "pkill -TERM -f '$JOBS/$1/' || true; echo 143 > $JOBS/$1/exit; echo cancelled $1"
    ;;
  clean-overlay)
    [ "${1:-}" = "--yes" ] || die "clean-overlay deletes the reproducible build cache; pass --yes"
    api_exec "set -e
if docker ps -q | xargs -r docker inspect --format '{{json .Mounts}}' | grep -q '$DOCKER_OVERLAY'; then
  echo 'a container is using $DOCKER_OVERLAY' >&2
  exit 1
fi
sudo rm -rf '$DOCKER_OVERLAY'
mkdir -p '$DOCKER_OVERLAY/upper' '$DOCKER_OVERLAY/work'
chmod 755 '$DOCKER_OVERLAY' '$DOCKER_OVERLAY/upper' '$DOCKER_OVERLAY/work'
echo 'reset $DOCKER_OVERLAY'
df -h /data | tail -1"
    ;;
  run)
    [ "${1:-}" = "--" ] && shift
    [ $# -gt 0 ] || usage
    id="$(new_id)"
    push_tree "$id"
    start_job "$id" "set -euo pipefail
export CLANKER_OUT=$JOBS/$id/out
mkdir -p \"\$CLANKER_OUT\"
cd /data/src/$id
$*" >/dev/null
    printf '%s\n' "$id"
    ;;
  nix)
    attr="${1:-}"
    shift || true
    attr="${attr#.#}"
    [ -n "$attr" ] || usage
    case "$attr" in
      *[!A-Za-z0-9_.#+=?-]*) die "unsafe flake attribute: $attr" ;;
    esac
    id="$(new_id)"
    push_tree "$id"
    ensure_docker_overlay || die "clanker docker overlay is not ready"
    nixbin="$(docker_nix_bin)"
    [ -n "$nixbin" ] || die "could not resolve clanker nix binary"

    inner="$(mktemp)"
    cat >"$inner" <<EOF
set -eu
cd /src
attempt=1
rc=1
while [ "\$attempt" -le 8 ]; do
  # Unsandboxed single-user Nix uses /homeless-shelter as a sentinel HOME.
  # Some builders create it; in this disposable container root it is safe to
  # remove between retries, and completed store paths remain reusable.
  rm -rf /homeless-shelter
  if $nixbin --extra-experimental-features 'nix-command flakes pipe-operators' \
    --option sandbox false \
    --option build-users-group '' \
    --option max-jobs 1 \
    --option cores 1 \
    --option substituters 'https://shaoyanji.cachix.org https://nix-cache-edge.jisifu.workers.dev https://cache.nixos.org' \
    --option trusted-public-keys 'shaoyanji.cachix.org-1:3XUZGFcaq5bXFKwtCR+POG81Hh6WfTqf50Bmz4VHpj0= delphi.edge-1:SAQXl68hP2k5mhlWOIXCyQXFD1rVelBB22oTKQkFzwk= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=' \
    build -L '.#$attr' --no-link --print-out-paths >/job/out.path 2>/job/build.log; then
    rc=0
    break
  fi
  rc=\$?
  if grep -q 'homeless-shelter' /job/build.log && [ "\$attempt" -lt 8 ]; then
    attempt=\$((attempt + 1))
    continue
  fi
  cat /job/build.log >&2
  exit "\$rc"
done
[ "\$rc" -eq 0 ] || { cat /job/build.log >&2; exit "\$rc"; }
cat /job/build.log
cat /job/out.path
$nixbin --extra-experimental-features 'nix-command flakes' path-info -S "\$(cat /job/out.path)" | tail -1
EOF
    api_put "$inner" "$JOBS/$id/inner.sh" 0700
    rm -f "$inner"

    start_container_job "$id" inner.sh >/dev/null
    printf '%s\n' "$id"
    if [ "${1:-}" = "--wait" ]; then
      rc=0
      bash "$here/clanker.sh" wait "$id" || rc=$?
      bash "$here/clanker.sh" logs "$id" 200
      exit "$rc"
    fi
    ;;
  closure)
    attr="${1:-}"
    attr="${attr#.#}"
    [ -n "$attr" ] || usage
    case "$attr" in
      *[!A-Za-z0-9_.#+=?-]*) die "unsafe flake attribute: $attr" ;;
    esac
    nix_eval_bin="$(command -v nix || true)"
    [ -n "$nix_eval_bin" ] || nix_eval_bin=/nix/var/nix/profiles/default/bin/nix
    expected_out="$("$nix_eval_bin" --extra-experimental-features 'nix-command flakes pipe-operators' eval --raw ".#$attr" 2>/dev/null)" ||
      die "could not evaluate the expected local output path for $attr; refusing an unverified closure import"
    case "$expected_out" in
      /nix/store/?*) ;;
      *) die "local output path for $attr is not a store path: $expected_out" ;;
    esac
    id="$(new_id)"
    push_tree "$id"
    ensure_docker_overlay || die "clanker docker overlay is not ready"
    nixbin="$(docker_nix_bin)"
    [ -n "$nixbin" ] || die "could not resolve clanker nix binary"
    nixstore="$(dirname "$nixbin")/nix-store"

    inner="$(mktemp)"
    cat >"$inner" <<EOF
set -eu
cd /src
if ! $nixbin --extra-experimental-features 'nix-command flakes pipe-operators' \
  --option sandbox false \
  --option build-users-group '' \
  --option substituters 'https://shaoyanji.cachix.org https://nix-cache-edge.jisifu.workers.dev https://cache.nixos.org' \
  --option trusted-public-keys 'shaoyanji.cachix.org-1:3XUZGFcaq5bXFKwtCR+POG81Hh6WfTqf50Bmz4VHpj0= delphi.edge-1:SAQXl68hP2k5mhlWOIXCyQXFD1rVelBB22oTKQkFzwk= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=' \
  build -L '.#$attr' --no-link --print-out-paths >/job/out.path 2>/job/build.log; then
  cat /job/build.log >&2
  exit 1
fi
cat /job/build.log
out=\$(cat /job/out.path)
$nixstore -qR "\$out" >/job/closure.paths
printf 'paths: '; wc -l </job/closure.paths
EOF
    api_put "$inner" "$JOBS/$id/docker-build.sh" 0755
    rm -f "$inner"

    start_container_job "$id" docker-build.sh >/dev/null
    printf '%s\n' "$id"
    rc=0
    bash "$here/clanker.sh" wait "$id" || rc=$?
    bash "$here/clanker.sh" logs "$id" 120
    if [ "$rc" -eq 0 ]; then
      mkdir -p "$SOUT/$id"
      api_get "$JOBS/$id/closure.paths" "$SOUT/$id/closure.paths"
      grep -Fqx "$expected_out" "$SOUT/$id/closure.paths" ||
        die "remote closure does not contain the locally evaluated output path"
      : >"$SOUT/$id/missing.paths"
      while IFS= read -r store_path; do
        case "$store_path" in
          /nix/store/?*) ;;
          *) die "remote closure contains a non-store path: $store_path" ;;
        esac
        [ -e "$store_path" ] || printf '%s\n' "$store_path" >>"$SOUT/$id/missing.paths"
      done <"$SOUT/$id/closure.paths"
      missing_count="$(wc -l <"$SOUT/$id/missing.paths")"
      if [ "$missing_count" -eq 0 ]; then
        echo 'closure already present in the local store'
      else
        api_put "$SOUT/$id/missing.paths" "$JOBS/$id/missing.paths"
        export_inner="$(mktemp)"
        cat >"$export_inner" <<EOF
set -eu
$nixstore --export \$(cat /job/missing.paths)
EOF
        api_put "$export_inner" "$JOBS/$id/docker-export.sh" 0755
        rm -f "$export_inner"
        export_cmd="bash $CONTAINER_RUNNER $(shq "$JOBS/$id") $(shq "/data/src/$id") $(shq "$DOCKER_OVERLAY") $(shq "$DOCKER_IMAGE") docker-export.sh"
        INSTABOX_EXEC_TIMEOUT=600 api_exec "$export_cmd | gzip -1 > $JOBS/$id/closure.nar.gz" >/dev/null
        api_get "$JOBS/$id/closure.nar.gz" "$SOUT/$id/closure.nar.gz"
        gzip -dc "$SOUT/$id/closure.nar.gz" | nix-store --import
        [ -e "$expected_out" ] || die "locally evaluated output path missing after import"
        printf 'imported %s missing paths into the local store; verified %s\n' "$missing_count" "$expected_out"
      fi
      rm -f "$SOUT/$id/closure.nar.gz" "$SOUT/$id/closure.paths" "$SOUT/$id/missing.paths"
    fi
    exit "$rc"
    ;;
  profile)
    # The lean toolbox, activated from this tree's pinned home-manager rather
    # than a floating `nix run home-manager`: a newer CLI against the library the
    # flake pins is how an activation half-applies.
    id="$(new_id)"
    push_tree "$id"
    start_job "$id" "set -euo pipefail
export PATH=\"\$HOME/.nix-profile/bin:\$PATH\"
cd /data/src/$id
nix build -L '.#homeConfigurations.clanker.activationPackage' --no-link --print-out-paths | tee $JOBS/$id/out.path
\"\$(cat $JOBS/$id/out.path)/activate\"
echo '== profile'
ls \"\$HOME/.nix-profile/bin\" | head -40
echo '== identity'
git config --global --get user.email || true
go version || true" >/dev/null
    printf '%s\n' "$id"
    if [ "${1:-}" = "--wait" ]; then
      rc=0
      bash "$here/clanker.sh" wait "$id" || rc=$?
      bash "$here/clanker.sh" logs "$id" 200
      exit "$rc"
    fi
    ;;
  browser)
    script="${1:-}"
    shift || true
    waitflag=0
    [ "${1:-}" = "--wait" ] && waitflag=1
    [ -n "$script" ] && [ -f "$script" ] || die 'browser needs a local session script: clanker.sh browser <script> [--wait]'
    id="$(new_id)"
    push_tree "$id"
    ensure_docker_overlay || die "clanker docker overlay is not ready"
    nixbin="$(docker_nix_bin)"
    [ -n "$nixbin" ] || die "could not resolve clanker nix binary"
    browser_ref="$(llm_agents_browser_ref)"
    api_put "$script" "$JOBS/$id/browser.sh" 0700

    inner="$(mktemp)"
    cat >"$inner" <<EOF
set -eu
mkdir -p /job/out /browser/home /browser/xdg-cache
export HOME=/browser/home XDG_CACHE_HOME=/browser/xdg-cache CLANKER_OUT=/job/out
cd /src
$nixbin --extra-experimental-features 'nix-command flakes pipe-operators' \
  --option sandbox false \
  --option build-users-group '' \
  --option builders '' \
  --option max-jobs 4 \
  --option cores 1 \
  --option substituters 'https://cache.numtide.com https://shaoyanji.cachix.org https://nix-cache-edge.jisifu.workers.dev https://cache.nixos.org' \
  --option trusted-public-keys 'niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g= shaoyanji.cachix.org-1:3XUZGFcaq5bXFKwtCR+POG81Hh6WfTqf50Bmz4VHpj0= delphi.edge-1:SAQXl68hP2k5mhlWOIXCyQXFD1rVelBB22oTKQkFzwk= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=' \
  shell --no-write-lock-file '$browser_ref' -c /bin/sh -c 'for fc in /nix/store/*-fontconfig-*/etc/fonts/fonts.conf; do [ -f "\$fc" ] || continue; export FONTCONFIG_FILE="\$fc"; break; done; exec /bin/sh /job/browser.sh'
EOF
    api_put "$inner" "$JOBS/$id/inner.sh" 0700
    rm -f "$inner"

    start_container_job "$id" inner.sh >/dev/null
    printf '%s\n' "$id"
    if [ "$waitflag" = 1 ]; then
      rc=0
      bash "$here/clanker.sh" wait "$id" || rc=$?
      bash "$here/clanker.sh" logs "$id" 200
      bash "$here/clanker.sh" result "$id" || true
      exit "$rc"
    fi
    ;;
  devshell)
    # Codespace-shaped without an image build: the tree travels, the flake's
    # devShell is the environment, and the command runs in clanker's overlay
    # container so a large toolchain lands on /data rather than the root disk.
    flake="${1:-}"
    shift || true
    cmd="${1:-bash -l}"
    waitflag=0
    if [ "${2:-}" = "--wait" ]; then
      waitflag=1
    elif [ "${1:-}" = "--wait" ]; then
      cmd="bash -l"
      waitflag=1
    fi
    [ -n "$flake" ] || usage
    case "$flake" in
      *'#'*) ;;
      *) flake="$flake#default" ;;
    esac
    flakeq="$(shq "$flake")"
    cmdq="$(shq "$cmd")"
    id="$(new_id)"
    push_tree "$id"
    ensure_docker_overlay || die "clanker docker overlay is not ready"
    nixbin="$(docker_nix_bin)"
    [ -n "$nixbin" ] || die "could not resolve clanker nix binary"

    inner="$(mktemp)"
    cat >"$inner" <<EOF
set -eu
cd /src
# bash -c, not -lc: a login shell re-sources /etc/profile and drops the
# devShell PATH, which turns a working shell into command-not-found (measured
# 2026-11-06).
$nixbin --extra-experimental-features 'nix-command flakes pipe-operators' \
  --option sandbox false \
  --option build-users-group '' \
  --option substituters 'https://shaoyanji.cachix.org https://nix-cache-edge.jisifu.workers.dev https://cache.nixos.org' \
  --option trusted-public-keys 'shaoyanji.cachix.org-1:3XUZGFcaq5bXFKwtCR+POG81Hh6WfTqf50Bmz4VHpj0= delphi.edge-1:SAQXl68hP2k5mhlWOIXCyQXFD1rVelBB22oTKQkFzwk= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=' \
  develop --accept-flake-config $flakeq --command bash -c $cmdq
EOF
    api_put "$inner" "$JOBS/$id/inner.sh" 0700
    rm -f "$inner"

    start_container_job "$id" inner.sh >/dev/null
    printf '%s\n' "$id"
    if [ "$waitflag" = 1 ]; then
      rc=0
      bash "$here/clanker.sh" wait "$id" || rc=$?
      bash "$here/clanker.sh" logs "$id" 200
      exit "$rc"
    fi
    ;;
  serve)
    # A service is a tmux session: nothing is published, so reachability is a
    # forward (`forward`) and the session outlives the channel that started it.
    name="${1:-}"
    port="${2:-2666}"
    shift 2 || true
    cmd="${1:-}"
    [ -n "$name" ] && [ -n "$cmd" ] || usage
    api_exec "set -e
export PATH=\"\$HOME/.nix-profile/bin:\$PATH\"
mkdir -p /data/svc
tmux has-session -t 'svc-$name' 2>/dev/null && { echo 'already running: svc-$name' >&2; exit 1; }
tmux new-session -d -s 'svc-$name' '$cmd'
printf '%s\n' '$port' > /data/svc/$name.port
sleep 1
tmux has-session -t 'svc-$name' >/dev/null && echo 'started svc-$name on the box at 127.0.0.1:$port'
tmux capture-pane -p -t 'svc-$name' | tail -5"
    ;;
  services)
    api_exec 'set +e
export PATH="$HOME/.nix-profile/bin:$PATH"
for f in /data/svc/*.port; do
  [ -e "$f" ] || continue
  n=$(basename "$f" .port)
  if tmux has-session -t "svc-$n" 2>/dev/null; then st=up; else st=down; fi
  printf "%-16s %-6s %s\n" "$n" "$(cat "$f")" "$st"
done
[ -e /data/svc ] && [ -z "$(ls -A /data/svc)" ] && echo "no services"
exit 0'
    ;;
  forward)
    port="${1:-}"
    [ -n "$port" ] || usage
    exec bash "$here/instabox.sh" forward "$BOX" "$port" "${2:-$port}"
    ;;
  stop-serve)
    name="${1:-}"
    [ -n "$name" ] || usage
    api_exec "export PATH=\"\$HOME/.nix-profile/bin:\$PATH\"; tmux kill-session -t 'svc-$name' 2>/dev/null && echo 'stopped svc-$name' || echo 'not running: svc-$name'; rm -f /data/svc/$name.port"
    ;;
  go)
    pkg="${1:-}"
    shift || true
    [ -n "$pkg" ] || usage
    id="$(new_id)"
    push_tree "$id"
    start_job "$id" "set -euo pipefail
cd /data/src/$id/$pkg
mkdir -p $JOBS/$id/out
go build -trimpath -o $JOBS/$id/out/$(basename "$pkg") .
ls -l $JOBS/$id/out" >/dev/null
    printf '%s\n' "$id"
    if [ "${1:-}" = "--wait" ]; then
      rc=0
      bash "$here/clanker.sh" wait "$id" || rc=$?
      bash "$here/clanker.sh" logs "$id" 100
      if [ "$rc" -eq 0 ]; then
        bash "$here/clanker.sh" result "$id"
      fi
      exit "$rc"
    fi
    ;;
  *)
    usage
    ;;
esac
