#!/usr/bin/env bash
# lumi-zettel-lane.sh — stage, publish and status for the lumi ZeroClaw zettel spool.
#
# Commands:
#   stage   PACKET         validate packet, mint note in a throwaway git worktree of
#                          the canonical vault, run the vault gates unweakened, emit
#                          a patch + meta into the spool
#   publish PACKET         apply a ready patch in a fresh worktree, push, then
#                          fast-forward the canonical vault
#   status  PACKET_OR_ID   compact JSON state for one packet
#
# Fail-closed: any validation or gate failure writes state=error and exits 1.
# The canonical vault is never mutated by `stage`; `publish` touches it only via
# a fast-forward merge after a successful non-force push. No secrets are read or
# printed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VAULT="${ZETTEL_VAULT:-/home/devji/vaults/personal}"
WORKSPACE="${ZETTEL_WORKSPACE:-/home/devji/.zeroclaw/workspace}"
SPOOL="${ZETTEL_SPOOL:-$WORKSPACE/zettel-spool}"
ORIGIN_HTTPS="https://github.com/shaoyanji/Obsidian-Git-Sync.git"
ORIGIN_SSH1="git@github.com:shaoyanji/Obsidian-Git-Sync.git"
ORIGIN_SSH2="ssh://git@github.com/shaoyanji/Obsidian-Git-Sync.git"
MAX_BODY=65536

# cleanup state for the EXIT trap (one temp worktree per invocation)
CLEANUP_WT=""
CLEANUP_TMP=""

cleanup() {
  if [ -n "$CLEANUP_WT" ]; then
    git -C "$VAULT" worktree remove --force "$CLEANUP_WT" >/dev/null 2>&1 || true
    # prune administrative entry if removal raced
    git -C "$VAULT" worktree prune >/dev/null 2>&1 || true
  fi
  if [ -n "$CLEANUP_TMP" ]; then
    rm -rf "$CLEANUP_TMP"
  fi
}
trap cleanup EXIT

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "required tool missing: $1"; }

# atomic_write PATH — read stdin into a temp file in the same dir, then mv.
atomic_write() {
  local dest="$1" tmp
  mkdir -p "$(dirname "$dest")"
  tmp="$(mktemp "$(dirname "$dest")/.tmp.XXXXXX")"
  cat >"$tmp"
  mv -f "$tmp" "$dest"
}

# state_write ID STATE [EXTRA_JSON] — write spool/state/<id>.json atomically.
state_write() {
  local id="$1" state="$2" extra="${3:-}"
  python3 - "$id" "$state" "$extra" "$SPOOL/state/$id.json" <<'PYEOF'
import json, sys, os, datetime
id_, state, extra, dest = sys.argv[1:5]
obj = {"id": id_, "state": state,
       "updated_at": datetime.datetime.now(datetime.timezone.utc).isoformat()}
if extra:
    obj.update(json.loads(extra))
os.makedirs(os.path.dirname(dest), exist_ok=True)
tmp = dest + ".tmp"
with open(tmp, "w") as fh:
    json.dump(obj, fh, indent=2)
    fh.write("\n")
os.replace(tmp, dest)
PYEOF
}

# fail_state ID MSG — record error state (best effort) and exit 1.
fail_state() {
  local id="$1" msg="$2" extra
  extra="$(python3 -c 'import json,sys; print(json.dumps({"error": sys.argv[1][:500]}))' "$msg")"
  state_write "$id" "error" "$extra" || true
  printf 'error: %s\n' "$msg" >&2
  exit 1
}

# packet_validate PACKET — validate packet JSON; print tab-separated
# id, title, tagcsv, moc on stdout. Errors to stderr, exit 1.
packet_validate() {
  python3 - "$1" "$MAX_BODY" <<'PYEOF'
import json, re, sys

path, max_body = sys.argv[1], int(sys.argv[2])
try:
    with open(path, "rb") as fh:
        pkt = json.load(fh)
except Exception as exc:
    sys.stderr.write(f"error: cannot read packet: {exc}\n")
    sys.exit(1)

def fail(msg):
    sys.stderr.write(f"error: {msg}\n")
    sys.exit(1)

if not isinstance(pkt, dict):
    fail("packet is not a JSON object")

pid = pkt.get("id")
if not isinstance(pid, str) or not re.fullmatch(r"[a-z0-9-]{1,100}", pid):
    fail("id must be lowercase alnum/dash, 1-100 chars")

title = pkt.get("title")
if not isinstance(title, str) or not title.strip() or len(title) > 200:
    fail("title must be nonempty, max 200 chars")

if pkt.get("type") != "zettel":
    fail("type must be 'zettel'")

tags = pkt.get("tags")
tagcsv = ""
if tags is not None:
    if not isinstance(tags, list):
        fail("tags must be an array, null, or absent")
    clean_tags = []
    for t in tags:
        if not isinstance(t, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", t):
            fail(f"tag not a simple string: {t!r}")
        clean_tags.append(t)
    tagcsv = ",".join(clean_tags)

moc = pkt.get("moc")
if moc is None:
    moc = ""
if not isinstance(moc, str):
    fail("moc must be a string or empty")
if "\n" in moc or "\x00" in moc or "\t" in moc:
    fail("moc must be a single line")

body = pkt.get("body")
if not isinstance(body, str) or not body.strip():
    fail("body must be a nonempty string")
if len(body.encode("utf-8")) > max_body:
    fail("body exceeds 64KiB")
if "[[...]]" in body:
    fail("body contains placeholder [[...]]")

positions = []
for section in ("## Claim", "## Context", "## Links"):
    idx = body.find(section)
    if idx < 0:
        fail(f"body missing section '{section}'")
    positions.append(idx)
if positions != sorted(positions):
    fail("sections must appear in order: ## Claim, ## Context, ## Links")

links = re.findall(r"\[\[([^\[\]|]+?)(?:\|[^\[\]]+?)?\]\]", body)
links = [lnk for lnk in links if lnk.strip() and lnk.strip() != "..."]
if len(links) < 2:
    fail("body needs at least two real wikilinks")

def clean(s):
    return s.replace("\t", " ").replace("\n", " ")

sys.stdout.write("\t".join([pid, clean(title), tagcsv, clean(moc)]) + "\n")
PYEOF
}

# validate_or_die PACKET — run packet_validate, die with its message on failure.
validate_or_die() {
  local packet="$1" errfile out
  errfile="$(mktemp)"
  if out="$(packet_validate "$packet" 2>"$errfile")"; then
    rm -f "$errfile"
    printf '%s\n' "$out"
  else
    err="$(head -1 "$errfile")"
    rm -f "$errfile"
    die "packet validation failed: ${err:-unknown}"
  fi
}

# require_canonical_clean_main — vault is a git repo, on main, clean worktree.
require_canonical_clean_main() {
  [ -d "$VAULT" ] || die "canonical vault missing: $VAULT"
  git -C "$VAULT" rev-parse --git-dir >/dev/null 2>&1 || die "vault is not a git repo"
  local branch
  branch="$(git -C "$VAULT" symbolic-ref --short HEAD 2>/dev/null || true)"
  [ "$branch" = "main" ] || die "canonical vault not on branch main (on '${branch:-detached}')"
  if [ -n "$(git -C "$VAULT" status --porcelain)" ]; then
    die "canonical vault worktree is not clean"
  fi
}

# worktree_paths WTDIR NOTE — list changed/untracked paths, enforcing the
# allowlist (the note itself, 010 - MOCs/*, docs/gates/*). One path per line.
worktree_paths() {
  python3 - "$1" "$2" <<'PYEOF'
import subprocess, sys

wt, note = sys.argv[1], sys.argv[2]
out = subprocess.run(["git", "-C", wt, "status", "--porcelain", "-z"],
                     capture_output=True, check=True).stdout
items = [e for e in out.split(b"\x00") if e]
paths = []
idx = 0
while idx < len(items):
    entry = items[idx]
    xy = entry[:2].decode()
    path = entry[3:].decode()
    if xy[0] in ("R", "C"):
        idx += 2  # rename entries carry a second NUL-separated path
    else:
        idx += 1
    paths.append(path)

bad = [p for p in paths
       if p != note and not p.startswith("010 - MOCs/") and not p.startswith("docs/gates/")]
if bad:
    sys.stderr.write("error: unexpected paths changed in worktree: " + ", ".join(bad) + "\n")
    sys.exit(1)
if not paths:
    sys.stderr.write("error: note creation produced no changes\n")
    sys.exit(1)
if note not in paths:
    sys.stderr.write(f"error: created note {note} not among changed paths\n")
    sys.exit(1)
for p in paths:
    print(p)
PYEOF
}

# make_temp_worktree BASE_REF — create worktree. Sets CLEANUP_TMP/CLEANUP_WT
# (used by the EXIT trap) and WT_RESULT. Must NOT be called in command
# substitution: the cleanup variables would not survive the subshell.
WT_RESULT=""
make_temp_worktree() {
  local base_ref="$1"
  WT_RESULT=""
  CLEANUP_TMP="$(mktemp -d)"
  CLEANUP_WT="$CLEANUP_TMP/wt"
  if ! git -C "$VAULT" worktree add --detach "$CLEANUP_WT" "$base_ref" >/dev/null 2>&1; then
    return 1
  fi
  WT_RESULT="$CLEANUP_WT"
}

# ---------------------------------------------------------------- stage ---
cmd_stage() {
  local packet="$1"
  [ -f "$packet" ] || die "packet not found: $packet"
  need git; need python3; need just; need mdq

  local fields id title tagcsv moc
  fields="$(validate_or_die "$packet")"
  id="$(printf '%s' "$fields" | cut -f1)"
  title="$(printf '%s' "$fields" | cut -f2)"
  tagcsv="$(printf '%s' "$fields" | cut -f3)"
  moc="$(printf '%s' "$fields" | cut -f4)"

  if [ -f "$SPOOL/state/$id.json" ] && grep -q '"state": "published"' "$SPOOL/state/$id.json" 2>/dev/null; then
    fail_state "$id" "packet already published; refusing to re-stage"
  fi

  mkdir -p "$SPOOL/work" "$SPOOL/ready" "$SPOOL/state"
  atomic_write "$SPOOL/work/$id.json" <"$packet"

  require_canonical_clean_main

  local base_commit base_ref
  base_commit="$(git -C "$VAULT" rev-parse HEAD)"
  if git -C "$VAULT" rev-parse --verify --quiet origin/main >/dev/null; then
    base_ref="origin/main"
  else
    base_ref="HEAD"
  fi

  if ! make_temp_worktree "$base_ref"; then
    fail_state "$id" "git worktree add failed"
  fi
  local wt="$WT_RESULT" tmpdir="$CLEANUP_TMP"

  # write body and invoke create_note.py inside the temp worktree
  if ! python3 - "$packet" "$tmpdir/body.md" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as fh:
    pkt = json.load(fh)
with open(sys.argv[2], "w") as out:
    out.write(pkt["body"])
PYEOF
  then
    fail_state "$id" "could not extract packet body"
  fi

  local args=(scripts/create_note.py --title "$title" --type zettel --tags "$tagcsv"
              --content "@$tmpdir/body.md")
  if [ -n "$moc" ]; then
    args+=(--moc "$moc")
  fi
  local create_out note
  if ! create_out="$(cd "$wt" && python3 "${args[@]}" 2>"$tmpdir/create.err")"; then
    fail_state "$id" "create_note.py failed: $(tail -1 "$tmpdir/create.err")"
  fi
  note="$(printf '%s\n' "$create_out" | head -1)"
  case "$note" in
    /*|*..*|"") fail_state "$id" "create_note.py returned suspicious path: '$note'" ;;
  esac
  [ -f "$wt/$note" ] || fail_state "$id" "created note missing at $note"

  # gates — strongest available, none weakened, nothing skipped
  local gate_err=""
  if ! (cd "$wt" && python3 scripts/lint_note.py --path "$note" --threshold 2) >"$tmpdir/lint.log" 2>&1; then
    gate_err="lint_note.py failed: $(tail -2 "$tmpdir/lint.log" | tr '\n' ' ')"
  elif ! (cd "$wt" && python3 scripts/check_zettel_structure.py --path "$note") >"$tmpdir/struct.log" 2>&1; then
    gate_err="check_zettel_structure.py failed: $(tail -2 "$tmpdir/struct.log" | tr '\n' ' ')"
  else
    if ! (cd "$wt" && just check-new-note "$note") >"$tmpdir/cnn.log" 2>&1; then
      gate_err="just check-new-note failed (nonzero exit — invalid or split-worthy): $(tail -2 "$tmpdir/cnn.log" | tr '\n' ' ')"
    elif ! (cd "$wt" && just check) >"$tmpdir/check.log" 2>&1; then
      gate_err="just check failed: $(tail -2 "$tmpdir/check.log" | tr '\n' ' ')"
    fi
  fi
  if [ -n "$gate_err" ]; then
    fail_state "$id" "$gate_err"
  fi

  # collect exactly the allowed changed paths
  local paths_out
  if ! paths_out="$(worktree_paths "$wt" "$note")"; then
    fail_state "$id" "worktree contained unexpected changes outside note/MOCs/gates"
  fi
  local paths=()
  while IFS= read -r line; do paths+=("$line"); done <<<"$paths_out"

  if ! (cd "$wt" && git add -- "${paths[@]}") 2>/dev/null; then
    fail_state "$id" "git add failed in temp worktree"
  fi

  (cd "$wt" && git diff --cached --binary) | atomic_write "$SPOOL/ready/$id.patch"
  (cd "$wt" && git diff --cached --stat) | atomic_write "$SPOOL/ready/$id.diffstat"
  [ -s "$SPOOL/ready/$id.patch" ] || fail_state "$id" "empty patch produced"

  # meta — exact paths array included
  python3 - "$packet" "$note" "$base_commit" "$SPOOL/ready/$id.meta.json" "${paths[@]}" <<'PYEOF'
import json, sys, os, datetime
packet, note, base, dest = sys.argv[1:5]
paths = sys.argv[5:]
with open(packet) as fh:
    pkt = json.load(fh)
obj = {
    "id": pkt["id"],
    "title": pkt["title"],
    "note": note,
    "base_commit": base,
    "created_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "paths": paths,
}
tmp = dest + ".tmp"
with open(tmp, "w") as fh:
    json.dump(obj, fh, indent=2)
    fh.write("\n")
os.replace(tmp, dest)
PYEOF

  # explicit unstage inside the temp worktree only (defensive — it is removed next)
  (cd "$wt" && git reset -q) >/dev/null 2>&1 || true

  state_write "$id" "ready" "$(python3 -c '
import json, sys
print(json.dumps({"note": sys.argv[1], "base_commit": sys.argv[2]}))' "$note" "$base_commit")"
  printf 'staged: %s ready at %s\n' "$id" "$SPOOL/ready/$id.patch"
}

# --------------------------------------------------------------- publish ---
cmd_publish() {
  local packet="$1"
  [ -f "$packet" ] || die "packet not found: $packet"
  need git; need python3

  local fields id title
  fields="$(validate_or_die "$packet")"
  id="$(printf '%s' "$fields" | cut -f1)"
  title="$(printf '%s' "$fields" | cut -f2)"

  local state_file="$SPOOL/state/$id.json" meta_file="$SPOOL/ready/$id.meta.json"
  local patch_file="$SPOOL/ready/$id.patch"
  [ -f "$state_file" ] || die "no state for $id — stage first"
  [ -f "$meta_file" ] || die "no meta for $id — stage first"
  [ -f "$patch_file" ] || die "no patch for $id — stage first"

  grep -q '"state": "ready"' "$state_file" || die "state is not ready for $id"

  require_canonical_clean_main

  # remote must be the expected upstream, verified by inspection
  local url
  url="$(git -C "$VAULT" config --get remote.origin.url 2>/dev/null || true)"
  case "$url" in
    "$ORIGIN_HTTPS"|"$ORIGIN_SSH1"|"$ORIGIN_SSH2"|"${ORIGIN_HTTPS%.git}"|"${ORIGIN_SSH1%.git}"|"${ORIGIN_SSH2%.git}") ;;
    *) die "canonical origin is not the expected upstream" ;;
  esac

  local head_commit base_commit
  head_commit="$(git -C "$VAULT" rev-parse HEAD)"
  base_commit="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["base_commit"])' "$meta_file")"
  [ "$base_commit" = "$head_commit" ] || \
    fail_state "$id" "base_commit differs from canonical HEAD — re-stage required"

  # read exact paths from meta
  local paths=()
  while IFS= read -r line; do paths+=("$line"); done < <(
    python3 -c 'import json,sys
for p in json.load(open(sys.argv[1]))["paths"]:
    print(p)' "$meta_file")
  [ "${#paths[@]}" -gt 0 ] || fail_state "$id" "meta has empty paths"

  if ! make_temp_worktree "$base_commit"; then
    fail_state "$id" "git worktree add failed"
  fi
  local wt="$WT_RESULT" tmpdir="$CLEANUP_TMP"

  if ! (cd "$wt" && git apply --check "$patch_file") 2>"$tmpdir/apply.err"; then
    fail_state "$id" "git apply --check failed: $(tail -1 "$tmpdir/apply.err")"
  fi
  if ! (cd "$wt" && git apply "$patch_file") 2>>"$tmpdir/apply.err"; then
    fail_state "$id" "git apply failed: $(tail -1 "$tmpdir/apply.err")"
  fi
  if ! (cd "$wt" && git add -- "${paths[@]}"); then
    fail_state "$id" "git add failed"
  fi

  # safe short title: alnum/space/dash/underscore only, truncated
  local safe_title
  safe_title="$(printf '%s' "$title" | tr -cd 'A-Za-z0-9 _-' | cut -c1-60)"
  [ -n "$safe_title" ] || safe_title="untitled"

  if ! (cd "$wt" && git -c user.name='lumi zettel lane' \
    -c user.email='lumi-zettel@localhost' \
    commit -q -m "zettel: $safe_title"); then
    fail_state "$id" "git commit failed"
  fi

  local new_commit
  new_commit="$(git -C "$wt" rev-parse HEAD)"

  if ! (
    cd "$wt" &&
      bash "$SCRIPT_DIR/push-guard.sh" origin main &&
      git push origin HEAD:refs/heads/main &&
      bash "$SCRIPT_DIR/push-guard.sh" --post origin main
  ) >"$tmpdir/push.log" 2>&1; then
    # scrub anything that looks like a credential before recording
    fail_state "$id" "git push failed: $(sed -E 's/[A-Za-z0-9_\-]{20,}/<redacted>/g' "$tmpdir/push.log" | tail -1)"
  fi

  # push succeeded — now fast-forward canonical (never ahead, never forced)
  if ! git -C "$VAULT" fetch origin main >/dev/null 2>&1; then
    fail_state "$id" "push succeeded but fetch failed — canonical left at $head_commit, remote has $new_commit; manual ff needed"
  fi
  local mb
  mb="$(git -C "$VAULT" merge-base HEAD origin/main)"
  if [ "$mb" != "$head_commit" ]; then
    fail_state "$id" "push succeeded but canonical HEAD is not an ancestor of origin/main — manual reconcile needed"
  fi
  if ! git -C "$VAULT" merge --ff-only origin/main >/dev/null 2>&1; then
    fail_state "$id" "push succeeded but ff-only merge failed — manual reconcile needed"
  fi

  state_write "$id" "published" "$(python3 -c '
import json, sys
print(json.dumps({"commit": sys.argv[1], "base_commit": sys.argv[2],
                  "note": json.load(open(sys.argv[3]))["note"]}))' \
    "$new_commit" "$base_commit" "$meta_file")"
  printf 'published: %s at %s\n' "$id" "$new_commit"
}

# ---------------------------------------------------------------- status ---
cmd_status() {
  local arg="$1" id
  if [ -f "$arg" ]; then
    id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$arg" 2>/dev/null)" \
      || die "cannot read id from packet: $arg"
  elif [[ "$arg" =~ ^[a-z0-9-]{1,100}$ ]]; then
    id="$arg"
  else
    die "status argument is neither a packet file nor a valid id"
  fi
  python3 - "$id" "$SPOOL" <<'PYEOF'
import json, sys, os
id_, spool = sys.argv[1], sys.argv[2]
out = {"id": id_, "state": "unknown"}
state_path = os.path.join(spool, "state", id_ + ".json")
meta_path = os.path.join(spool, "ready", id_ + ".meta.json")
if os.path.exists(state_path):
    with open(state_path) as fh:
        out.update(json.load(fh))
if os.path.exists(meta_path):
    with open(meta_path) as fh:
        meta = json.load(fh)
    out.setdefault("note", meta.get("note"))
    out.setdefault("base_commit", meta.get("base_commit"))
    out["paths"] = meta.get("paths", [])
    out["created_at"] = meta.get("created_at")
print(json.dumps(out, separators=(",", ":")))
PYEOF
}

# ------------------------------------------------------------------ main ---
main() {
  [ $# -ge 1 ] || die "usage: lumi-zettel-lane.sh {stage|publish|status} PACKET_OR_ID"
  local cmd="$1"; shift
  case "$cmd" in
    stage)   [ $# -eq 1 ] || die "stage needs exactly one PACKET"; cmd_stage "$1" ;;
    publish) [ $# -eq 1 ] || die "publish needs exactly one PACKET"; cmd_publish "$1" ;;
    status)  [ $# -eq 1 ] || die "status needs exactly one PACKET_OR_ID"; cmd_status "$1" ;;
    *) die "unknown command: $cmd" ;;
  esac
}

main "$@"
