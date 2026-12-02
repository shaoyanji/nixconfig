#!/usr/bin/env bash
# Regression fixture for the iets small-host stack rescue
# (`_iets_patch_smallstack` in scripts/task/lib/iets.sh, commit 3bd8270c).
#
# WHAT IT PROVES. The evaluator thread asks pthread for a fixed 4 GiB
# (MAIN_STACK). glibc maps thread stacks without MAP_NORESERVE, so the
# overcommit heuristic refuses the mmap on any host whose memory plus swap is
# under 4 GiB — lumi (961 MiB, no swap) could never spawn the thread and
# every eval gate silently paid a full `nix eval`. The rescue rewrites the
# movabs immediate to a 256 MiB cap.
#
# The cap is a magic number unless it is checked against a real host, so this
# reads the floor from the compiled inventory (every `is_nix` host's first
# `<n> MiB|GiB` in hardware.ram, minimum over the fleet) instead of
# repeating a number here: the old 4 GiB reserve fails, and so does any cap
# above the smallest host. Both the past mistake and a too-greedy cap fail.
#
# BYTE SAFETY. The rewrite must touch exactly the movabs sites and nothing
# else, leave a decoy needle (the same 8 bytes after a non-movabs prefix)
# alone, and refuse a binary that carries no site at all — a silent no-op copy
# would be handed to resolve_iets and trusted by the probe.
#
# Nothing here is evaluated, built, or networked: a byte fixture in a temp dir
# and the inventory read as TOML.
#
# Exit: 0 every case behaves, 1 a case failed, 2 the fixture cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
lib="$repo/scripts/task/lib/iets.sh"
inv="$repo/inventory.toml"

command -v python3 >/dev/null 2>&1 || { echo "fixture: python3 required" >&2; exit 2; }
[ -f "$lib" ] || { echo "fixture: $lib missing" >&2; exit 2; }
[ -f "$inv" ] || { echo "fixture: $inv missing" >&2; exit 2; }
grep -q '^_iets_patch_smallstack()' "$lib" \
  || { echo "fixture: $lib has no _iets_patch_smallstack (the rescue is gone)" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

python3 - "$lib" "$inv" "$tmp" <<'PY'
import os, re, subprocess, sys, tomllib

lib, inv, tmp = sys.argv[1:4]

RESERVED = (4 << 30).to_bytes(8, "little")  # MAIN_STACK, the unpatched reserve
MOVABS = b"\x48\xb8"                         # movabs r64, imm64
UNITS = {"B": 1, "KiB": 1 << 10, "MiB": 1 << 20, "GiB": 1 << 30, "TiB": 1 << 40}

fails = 0


def check(name, ok, detail=""):
    global fails
    if ok:
        print("ok   %s" % name)
    else:
        fails += 1
        print("FAIL %s%s" % (name, (" — " + detail) if detail else ""))


def make(name, sites, decoy, tail):
    """Write a fixture whose movabs sites carry sample sites; return its path
    and the payload offsets the patch is expected to rewrite."""
    if sites == 0 and not decoy:
        body = bytearray(b"\x7fELF fixture with no MAIN_STACK immediate")
        body += b"\x90" * 16
    else:
        body = bytearray(b"\x7fELF fixture payload")
        hits = []
        for _ in range(sites):
            body += MOVABS
            hits.append(len(body))
            body += RESERVED + b"\x90" * 5
        if decoy:
            body += b"\x48\x8b" + RESERVED   # needle, but not an imm64 site
        if tail:
            body += MOVABS
            hits.append(len(body))
            body += RESERVED + b"\xc3"
    body += b"\x00trailer"
    path = os.path.join(tmp, name)
    with open(path, "wb") as f:
        f.write(bytes(body))
    os.chmod(path, 0o755)
    return path, hits if sites or tail else []


def patch(src, dst):
    return subprocess.run(
        ["bash", "-c", '. "$1"; _iets_patch_smallstack "$2" "$3"', "_", lib, src, dst],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).returncode


# --- the fix as landed: two movabs sites, one decoy needle -------------------
src, hits = make("good.bin", 1, decoy=True, tail=True)
dst = os.path.join(tmp, "good.patched")
rc = patch(src, dst)
check("patch exits 0 on a binary with movabs sites", rc == 0, "exit %d" % rc)
if rc == 0 and os.path.exists(dst):
    with open(src, "rb") as f:
        before = f.read()
    with open(dst, "rb") as f:
        after = f.read()
    check("patched copy is the same length", len(before) == len(after),
          "%d -> %d" % (len(before), len(after)))
    check("patched copy is executable", os.access(dst, os.X_OK))
    # 4 GiB and 256 MiB differ only in bytes 3-4 of the u64 immediate, so
    # the only legal diffs are those two bytes inside each site payload.
    expect = {o + i for o in hits for i in range(8)}
    changed = {i for i in range(min(len(before), len(after))) if before[i] != after[i]}
    check("no byte outside the movabs payloads changed", not (changed - expect),
          "changed outside a site: %s" % sorted(changed - expect))
    check("every movabs payload was rewritten",
          bool(hits) and all(after[o:o + 8] != before[o:o + 8] for o in hits),
          "a site kept the 4 GiB immediate")
    caps = {after[o:o + 8] for o in hits}
    check("every site carries one cap", len(caps) == 1,
          "sites disagree: %s" % [c.hex() for c in caps])
    if caps:
        cap = int.from_bytes(caps.pop(), "little")
        check("the rescue shrinks the reservation", cap < int.from_bytes(RESERVED, "little"),
              "cap %d >= 4 GiB reserve" % cap)
        # the smallest host that evaluates nix is the floor the cap must fit
        data = tomllib.load(open(inv, "rb"))
        rows = []
        for name, host in (data.get("hosts") or {}).items():
            if not host.get("is_nix"):
                continue
            m = re.search(r"([\d.]+)\s*(B|KiB|MiB|GiB|TiB)\b",
                          ((host.get("hardware") or {}).get("ram") or ""))
            if m:
                rows.append((int(float(m.group(1)) * UNITS[m.group(2)]), name))
        if rows:
            floor, who = min(rows)
            check("the cap fits the smallest nix host", cap <= floor,
                  "cap %d > %s (%d bytes)" % (cap, who, floor))
            print("     cap %d bytes, smallest nix host %s at %d bytes" % (cap, who, floor))
        else:
            check("the cap fits the smallest nix host", False,
                  "no is_nix host carries a parseable hardware.ram")

# --- a binary with no site: refuse, do not hand back an unpatched copy -------
src2, _ = make("bare.bin", 0, decoy=False, tail=False)
dst2 = os.path.join(tmp, "bare.patched")
rc2 = patch(src2, dst2)
check("patch refuses a binary with no MAIN_STACK site", rc2 != 0, "exit %d" % rc2)
check("no copy is left behind on refusal", not os.path.exists(dst2))

# --- a decoy-only binary is also refused (a needle is not a site) -----------
src3, _ = make("decoy.bin", 0, decoy=True, tail=False)
dst3 = os.path.join(tmp, "decoy.patched")
check("patch refuses a needle with no movabs prefix", patch(src3, dst3) != 0)
check("no copy is left behind for a decoy", not os.path.exists(dst3))

sys.exit(1 if fails else 0)
PY
