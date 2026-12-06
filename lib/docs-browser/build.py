#!/usr/bin/env python3
"""build.py — index a pool's document trees for lib/docs-browser/index.html.

The output is the media library's `.index.json` shape (the one `media-relay-index`
writes and `lib/media-relay/api.py` reads), so the two pages share a schema
instead of inventing a second one:

    {"schema_version": 1, "generated": "...", "root": "/srv/data",
     "count": N, "bytes": N,
     "files": [{"path", "name", "dir", "ext", "size", "mtime", "kind", "sha256"}]}

`path` is relative to the pool root, which is what keeps the page portable: the
same manifest works served over HTTP or opened from disk.

Two artefacts are written, and they are not rivals:

  manifest.json  the rows, for anything else that wants to read them
  index.html     the page with the rows inlined, so a double-click works —
                 `fetch()` of a sibling file is blocked on file:// by design

Usage:
  build.py                        # index documents books recipes german work
  build.py --include documents    # one tree
  build.py --with-archive         # default trees plus archive/
  build.py --no-hash              # skip sha256 (fast, no duplicate view)
  build.py --out-dir /tmp/x       # write somewhere else
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import time
from pathlib import Path

SCHEMA_VERSION = 1
SITE = Path(__file__).resolve().parent / "index.html"
POOL = Path("/srv/data")
# The document trees, not the whole pool: `p/` alone is 120k files and the
# manifest is meant to be a page you can open, not a database you must host.
DEFAULT_INCLUDE = ("documents", "books", "recipes", "german", "work")
SKIP_DIRS = {".git", "node_modules", "__pycache__", "@eaDir", ".Trash-1000", ".crush"}
SKIP_FILES = {".DS_Store"}

EXT_KIND = {
    "pdf": "document", "epub": "document", "mobi": "document", "azw3": "document",
    "djvu": "document", "docx": "document", "doc": "document", "odt": "document",
    "rtf": "document", "pages": "document", "tex": "document",
    "xlsx": "sheet", "xls": "sheet", "csv": "sheet", "ods": "sheet",
    "pptx": "slide", "ppt": "slide", "key": "slide",
    "md": "text", "txt": "text", "json": "text", "yml": "text", "yaml": "text",
    "sh": "text", "py": "text", "typ": "text", "toml": "text", "nix": "text",
    "html": "text", "htm": "text", "css": "text", "js": "text", "log": "text",
    "sgf": "text",
    "jpg": "image", "jpeg": "image", "png": "image", "gif": "image",
    "webp": "image", "heic": "image", "svg": "image",
    "mp4": "media", "mkv": "media", "mov": "media", "webm": "media",
    "mp3": "media", "flac": "media", "m4b": "media", "wav": "media",
    "zip": "archive", "7z": "archive", "tar": "archive", "gz": "archive",
    "tgz": "archive", "xz": "archive", "zst": "archive", "rar": "archive",
}


def kind_of(ext: str) -> str:
    return EXT_KIND.get(ext, "other")


def sha256_of(path: Path, cap: int) -> str:
    """Hash a file, or skip it when it is bigger than `cap`.

    A 3 GB book and a 3 KB note both want a row; only the note is worth reading
    twice for a duplicate check, and the cap says so out loud. Empty files are
    deliberately unhashed: they all share one digest, so hashing them turns four
    sentinels into one enormous "duplicate group" that means nothing.
    """
    try:
        size = path.stat().st_size
        if size == 0 or size > cap:
            return ""
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1 << 20), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return ""


def write_atomic(path: Path, text: str) -> None:
    """Replace atomically; fall back in-place only when a temp file is denied."""
    tmp = path.with_name(f".{path.name}.tmp-{os.getpid()}")
    try:
        try:
            tmp.write_text(text, encoding="utf-8")
        except PermissionError:
            if not path.is_file() or not os.access(path, os.W_OK):
                raise
            path.write_text(text, encoding="utf-8")
            return
        os.replace(tmp, path)
    finally:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass


def walk(root: Path, include, hash_max: int, do_hash: bool, all_files: bool):
    rows = []
    for top in include:
        base = root / top
        if not base.is_dir():
            print(f"skip {top}: not a directory under {root}", file=sys.stderr)
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
            for name in sorted(filenames):
                if name in SKIP_FILES or name.endswith((".aria2", ".part")):
                    continue
                # Sentinels and editor leftovers are not documents; `--all`
                # indexes them when the point is auditing the tree itself.
                if name.startswith(".") and not all_files:
                    continue
                full = Path(dirpath) / name
                try:
                    st = full.lstat()
                except OSError:
                    continue
                if not full.is_file():
                    continue
                rel = full.relative_to(root).as_posix()
                ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
                parent = Path(rel).parent.as_posix()
                rows.append({
                    "path": rel,
                    "name": name,
                    "dir": "" if parent == "." else parent,
                    "ext": ext,
                    "size": st.st_size,
                    "mtime": int(st.st_mtime),
                    "kind": kind_of(ext),
                    "sha256": sha256_of(full, hash_max) if do_hash else "",
                })
    rows.sort(key=lambda r: r["path"])
    return rows


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", default=str(POOL), help="pool root (default /srv/data)")
    ap.add_argument("--out-dir", default=str(POOL), help="where manifest.json and index.html land")
    ap.add_argument("--include", nargs="+", default=list(DEFAULT_INCLUDE), help="trees to index")
    ap.add_argument("--with-archive", action="store_true", help="add archive/ to the selected trees")
    ap.add_argument("--out-name", default="index.html", help="page filename")
    ap.add_argument("--no-hash", action="store_true", help="skip sha256 (no duplicate view)")
    ap.add_argument("--all", action="store_true", help="include dotfiles/sentinels (.nomedia, .plexignore)")
    ap.add_argument("--hash-max-mb", type=int, default=64, help="skip hashing above this size")
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args()

    root = Path(args.root).resolve()
    out = Path(args.out_dir).resolve()
    if not root.is_dir():
        print(f"no such pool root: {root}", file=sys.stderr)
        return 2
    if not SITE.is_file():
        print(f"missing page template: {SITE}", file=sys.stderr)
        return 2

    include = list(args.include)
    if args.with_archive and "archive" not in include:
        include.append("archive")

    rows = walk(root, include, args.hash_max_mb << 20, not args.no_hash, args.all)
    manifest = {
        "schema_version": SCHEMA_VERSION,
        "generated": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "root": str(root),
        "include": include,
        "count": len(rows),
        "bytes": sum(r["size"] for r in rows),
        "files": rows,
    }

    out.mkdir(parents=True, exist_ok=True)
    # Compact separators: this is a payload, not a config a person diffs.
    payload = json.dumps(manifest, ensure_ascii=False, separators=(",", ":"))
    write_atomic(out / "manifest.json", payload + "\n")

    html = SITE.read_text(encoding="utf-8")
    marker = "/*__MANIFEST__*/"
    if marker not in html:
        print(f"template has no {marker} marker: {SITE}", file=sys.stderr)
        return 2
    # `<` is escaped so a filename can never close the script element early.
    safe = payload.replace("<", "\\u003c").replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")
    # count=1: only the payload slot is substituted. Replacing every occurrence
    # put the whole manifest inside a JS string literal and broke the page.
    write_atomic(out / args.out_name, html.replace(marker, safe, 1))

    if not args.quiet:
        print(f"{len(rows)} files · {manifest['bytes'] / (1 << 20):.1f} MiB · {manifest['generated']}")
        print(f"wrote {out / 'manifest.json'}")
        print(f"wrote {out / args.out_name}")
        print(f"open:  file://{out / args.out_name}")
        print("note:  no server needed — the index is inlined in the page")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
