#!/usr/bin/env bash
# nix-style-check.sh — the per-file alias gate. For the pure-alias set below,
# builtins.X and lib.X are literally the same function; a file spelling both
# mixes two vocabularies and reads as an unfinished unification. The
# per-file-majority sweeps (lib/*.nix, modules/, flake/) unified every file on
# 2026-11-24 — this keeps a refactor from re-introducing a minority spelling.
# One scanner pass, no eval; a failure names file and function.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

python3 - "$@" <<'PYEOF'
import os
import re
import sys

fns = ["attrNames", "attrValues", "catAttrs", "concatStringsSep", "elem", "elemAt", "filter",
  "filterAttrs", "foldl'", "genList", "getAttr", "hasAttr", "head", "isAttrs", "isList", "isString",
  "length", "listToAttrs", "mapAttrs", "tail", "throw", "toJSON", "toString"]

roots = sys.argv[1:] or ["lib", "modules", "flake", "hosts"]
pipe_re = re.compile(r"(builtins|lib)\.filter\b.*\|>[ \t]*(builtins|lib)\.length[ \t]*;?[ \t]*$")
proj_re = re.compile(r"(?:builtins|lib)\.map\s*\(([a-zA-Z_]+): \1\.[a-zA-Z_]+ ?\)")
alias_res = {
    fn: (re.compile(r"builtins\." + re.escape(fn) + r"\b"), re.compile(r"lib\." + re.escape(fn) + r"\b"))
    for fn in fns
}

def files():
    for root in roots:
        if os.path.isfile(root):
            if root.endswith(".nix"):
                yield root
            continue
        for base, dirs, names in os.walk(root):
            if base == "modules" and "secrets" in dirs:
                dirs.remove("secrets")
            elif base.startswith("modules/secrets"):
                dirs[:] = []
                continue
            for name in names:
                if name.endswith(".nix"):
                    yield os.path.join(base, name)

fail = False
for path in files():
    try:
        text = open(path, encoding="utf-8").read()
    except UnicodeDecodeError:
        text = open(path, encoding="utf-8", errors="replace").read()
    for fn in fns:
        br, lr = alias_res[fn]
        if br.search(text) and lr.search(text):
            print(f"nix-style FAIL: {path} mixes builtins.{fn} and lib.{fn}", file=sys.stderr)
            fail = True

    lines = text.splitlines()
    pipe_hits = [(i + 1, line) for i, line in enumerate(lines) if pipe_re.search(line)]
    if pipe_hits:
        print(f"nix-style FAIL: {path} pipes filter |> length — spell it lib.count", file=sys.stderr)
        for nr, line in pipe_hits:
            print(f"{path}:{nr}:{line}", file=sys.stderr)
        fail = True

    proj_hits = [(i + 1, line) for i, line in enumerate(lines) if proj_re.search(line)]
    if proj_hits:
        print(f"nix-style FAIL: {path} maps a field projection — spell it catAttrs", file=sys.stderr)
        for nr, line in proj_hits:
            print(f"{path}:{nr}:{line}", file=sys.stderr)
        fail = True

if not fail:
    print("nix-style ok: no file mixes builtins./lib. spellings of the same pure alias, no filter|>length pipes, no field-projection maps")
else:
    sys.exit(1)
PYEOF
