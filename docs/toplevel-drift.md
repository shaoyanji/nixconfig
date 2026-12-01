# Toplevel drift: one tree, two derivations

Two evaluations of the same commit can print different `system.build.toplevel`
drv paths. Nothing is wrong with the config: the **flake source copy** differs,
and a NixOS toplevel embeds that copy, so its hash moves with it.

Measured on delphi, 2026-12-01, commit `c91730ad`, tree clean:

| Where | Toplevel | Flake source | Files |
| :--- | :--- | :--- | ---: |
| `nix build` as devji | `s53vr4qmy8hwi…` | `pn34ri6w25fj…` | 1626 |
| `nixos-rebuild switch` (sudo) | `ygjvbmwbw1wsadx…` | `7kzvdsfhd4p82…` | 1649 |

`diff -rq` between the two sources reports only the two git submodules —
`modules/secrets` (8 files) and `projects/neocities-dragoncourt` — 23 files
total. One copy came from the **git tree**, where a submodule is a gitlink
(mode 160000) and materialises as an empty directory; the other came from a
**plain directory copy** of the working tree, which carries the checked-out
contents. 1626 matches `git ls-files | wc -l`; 1649 adds the submodule files.

The toplevel picks this up because a unit inside it embeds the whole flake
source, which is why the build log carries
`builtins.derivation … references the store path '…-source' without a proper
context`. Any byte of difference in the source — including a submodule's
ciphertext — gives a new toplevel.

## What selects the copy

Not an eval option. Holding the ref, binary and tree fixed, only the cache
changes the answer:

| `XDG_CACHE_HOME` | `eval-cache` | Source copy | Toplevel |
| :--- | :--- | :--- | :--- |
| fresh | default | `7kzv…` directory | `ygjvbmwb` |
| fresh | `false` | `7kzv…` directory | `ygjvbmwb` |
| default (`~/.cache/nix`) | default | `pn34…` git tree | `s53vr4qm` |
| default | `false` | `pn34…` git tree | `s53vr4qm` |

`--impure`, `.` versus `git+file://` and `--option eval-cache false` all left
the answer unchanged; a fresh cache directory flipped it back every time. The
per-user flake source cache under `~/.cache/nix` memoises whichever copy was
produced first, so the same command keeps returning the same derivation for as
long as that entry lives.

`?submodules=1` does **not** rescue the git-tree copy: it still produced the
empty-gitlink directories. Submodule content reaches the evaluation only when
the source is a directory copy.

`nixos-rebuild switch` runs under `sudo`, so it reads `/root`'s own cache and
gets the directory copy — which is why it disagreed with a devji pre-build. The
switch was right; generation 345 records `c91730ad` and activation succeeded.

## The rule

Do not compare toplevel drv paths across users or caches; compare the commit.
`nixos-rebuild list-generations` prints `Configuration Revision` per generation,
and that is the claim worth making about what a host runs.

When a drv path is genuinely wanted before a switch, evaluate it the way the
switch will:

```bash
sudo nix eval --raw ".#nixosConfigurations.<host>.config.system.build.toplevel.drvPath"
# or, staying as the user, force the cold route:
XDG_CACHE_HOME="$(mktemp -d)" nix eval --raw ".#nixosConfigurations.<host>.config.system.build.toplevel.drvPath"
```

A `REMOTE_BUILD=1` switch refuses on the other copy's derivations, because
`max-jobs 0` cannot build the wrappers the directory copy implies; that refusal
is a cache mismatch, not a missing substituter.
