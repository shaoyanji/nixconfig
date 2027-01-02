#!/usr/bin/env python3
"""
ci-affected-hosts.py - which hosts this push builds, and on which runner.

This is the whole of `.github/workflows/nixcachix.yml`'s `Detect affected hosts`
step: the dispatch branch, the path rules, the shared-change strategy and the
`GITHUB_OUTPUT` lines. The workflow calls it in one command so `task
checks:ci:affected` proves the code CI runs, not a copy of it.

Maps changed paths to fleet hosts across all kinds (nixos, darwin, home) and
architectures, and routes each host to its runner:
  x86_64-linux   -> ubuntu-latest
  aarch64-linux  -> ubuntu-24.04-arm
  aarch64-darwin -> macos-latest
  x86_64-darwin  -> macos-13

Eligibility is `inventory.toml`, never a list in here: `status = "active"` and
`ci = false` decide, and a host that is neither is not a check target.

A shared-Nix change (`modules/`, `flake/`, `lib/`, ...) has three strategies:
  anchor (default) - one host per runner SHAPE `(kind, arch)`, because the shape
                     is what a runner proves. Anchoring to frieren alone left
                     delphi's aarch64 module graph unproven on every `modules/`
                     fix. A `home` config is its own shape: `homeConfigurations.
                     <host>` is one user's graph with no system layer under it,
                     so no other home entry stands in for it. A kind the fleet
                     has but no eligible host for is named in the reason rather
                     than dropped silently.
  all              - every CI-eligible active host
  none             - only the hosts whose own `hosts/<name>/` was touched

Offline inputs for the fixture: `--inventory PATH` and `--files-from PATH`
replace `inventory.toml` and `git diff`, so no eval, git or network is needed.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
INVENTORY_FILE = REPO_ROOT / "inventory.toml"

RUNNER_MAP = {
    "x86_64-linux": "ubuntu-latest",
    "aarch64-linux": "ubuntu-24.04-arm",
    "aarch64-darwin": "macos-latest",
    "x86_64-darwin": "macos-13",
}

NON_BUILD_PATTERNS = [
    r"^\.agents/",
    r"^docs/",
    # The note snapshot is data Nix reads for docs and checks, not a host input;
    # a note refresh must not warm host closures on every CI run.
    r"^lib/agent-notes/",
    r"^taskfiles/",
    r"^scripts/",
    r"^\.github/",
    r"^\.gitignore$",
    r"^LICENSE$",
    r"^inventory\.toml$",
    r"^Taskfile\.yml$",
    r".*\.md$",
    r".*\.txt$",
    r"^\.sops\.yaml$",
]

SHARED_NIX_PATTERNS = [
    r"^flake\.nix$",
    r"^flake\.lock$",
    r"^flake/",
    r"^modules/",
    r"^lib/",
    r"^overlays/",
    r"^hosts/common/",
]

# Markdown compiled straight into host closures (lib/home-agents.nix reads
# hermes-persona/AGENTS.md and the *-PREAMBLE.md files; hermes-user.nix packages
# hermes-persona/, personas/, and skills/). Checked before NON_BUILD_PATTERNS
# so a persona edit advances deploy-delphi instead of reading as docs.
PACKAGED_MD_PATTERNS = [
    r"^modules/user/ai/hermes-persona/.*\.md$",
    r"^modules/user/ai/personas/.*\.md$",
    r"^modules/user/ai/skills/.*\.md$",
    r"^docs/agent-context/(HOME|WORKER)-PREAMBLE\.md$",
]


def get_flake_attr(kind, name):
    if kind == "nixos":
        return f"nixosConfigurations.{name}.config.system.build.toplevel"
    elif kind == "darwin":
        return f"darwinConfigurations.{name}.config.system.build.toplevel"
    elif kind == "home":
        return f"homeConfigurations.{name}.activationPackage"
    return None


def get_flake_attrs(kind, name, category):
    """The artifacts CI builds for this host.

    Deliberately the toplevel only. An embedded host's `sdImage` is NOT a cachix
    artifact: its Raspberry Pi kernel is not on cache.nixos.org, so building it in
    CI is a long runner job that caches something no deploy substitutes — the
    image is flashed, once, from a local build. Adding it here turned a host's
    image build into routine CI load for no cache benefit.
    """
    primary = get_flake_attr(kind, name)
    return [primary] if primary else []


def load_fleet_hosts(inventory_file=None):
    inventory_file = Path(inventory_file) if inventory_file else INVENTORY_FILE
    if not inventory_file.exists():
        fallback_host = {
            "host": "frieren",
            "kind": "nixos",
            "arch": "x86_64-linux",
            "os": "ubuntu-latest",
            "attr": "nixosConfigurations.frieren.config.system.build.toplevel",
        }
        return {"frieren": fallback_host}, {"frieren": fallback_host}, set()

    with open(inventory_file, "rb") as f:
        inv = tomllib.load(f)

    hosts = inv.get("hosts", {})
    all_nix_hosts = {}
    active_hosts = {}
    ci_excluded = set()

    for h, data in hosts.items():
        kind = data.get("kind", "")
        if kind not in ["nixos", "darwin", "home"]:
            continue

        arch = data.get("arch", "x86_64-linux")
        attr = get_flake_attr(kind, h)
        runner_os = RUNNER_MAP.get(arch, "ubuntu-latest")

        host_info = {
            "host": h,
            "kind": kind,
            "arch": arch,
            "os": runner_os,
            "attr": attr,
            "attrs": get_flake_attrs(kind, h, data.get("category", "")),
        }
        all_nix_hosts[h] = host_info

        if data.get("status") == "active":
            active_hosts[h] = host_info
            ci_val = data.get("ci")
            if ci_val is False or (isinstance(ci_val, str) and ci_val.strip().lower() == "false"):
                ci_excluded.add(h)

    return all_nix_hosts, active_hosts, ci_excluded


def run_git_cmd(cmd):
    try:
        res = subprocess.run(
            cmd,
            cwd=str(REPO_ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            check=True,
        )
        return res.stdout.strip()
    except subprocess.CalledProcessError:
        return ""


def get_commit_message():
    return run_git_cmd(["git", "log", "-1", "--pretty=%B"])


def read_file_list(path):
    with open(path, encoding="utf-8") as f:
        return [line.strip() for line in f if line.strip()]


def get_changed_files(base=None, head=None, working_tree=False):
    if working_tree:
        out = run_git_cmd(["git", "status", "--porcelain"])
        files = []
        for line in out.splitlines():
            if line:
                path = line[3:].strip()
                if " -> " in path:
                    path = path.split(" -> ")[1].strip()
                files.append(path)
        return list(set(files))

    if not base:
        if run_git_cmd(["git", "rev-parse", "--verify", "origin/main"]):
            base = "origin/main"
        else:
            base = "HEAD~1"

    if not head:
        head = "HEAD"

    diff_out = run_git_cmd(["git", "diff", "--name-only", f"{base}...{head}"])
    if not diff_out and base != "HEAD~1":
        diff_out = run_git_cmd(["git", "diff", "--name-only", "HEAD~1...HEAD"])

    return [f.strip() for f in diff_out.splitlines() if f.strip()]


# `[ci all]` is a sweep of the whole fleet, so it is honoured narrowly: only as the
# trailing marker of the commit SUBJECT (the first line; GitHub's squash appends
# ` (#N)` after it), and only on the refs that mean it. The auto-upgrade PR branch
# carries it, and so does main once that PR is squash-merged. Anywhere else it is
# prose: 51711e44 mentioned the marker mid-subject while describing it, and the push
# built 15 hosts, minyx's kernel included. A feature branch that wants the sweep
# dispatches `host=all`.
CI_ALL_SUBJECT = re.compile(r"\[ci all\]\s*(\(#\d+\))?\s*$", re.IGNORECASE)
CI_ALL_REFS = ("refs/heads/chore/auto-upgrade-pins", "refs/heads/main")


def ci_all_requested(msg, ref=None):
    subject = (msg or "").strip().splitlines()[0] if (msg or "").strip() else ""
    if not CI_ALL_SUBJECT.search(subject):
        return False
    return ref is None or ref in CI_ALL_REFS


def parse_commit_directives(msg, active_hosts, all_nix_hosts=None, ci_excluded=(), ref=None):
    if not msg:
        return None, None

    if re.search(r"\[(skip ci|ci skip|no ci)\]", msg, re.IGNORECASE):
        return [], "Skipped via commit message directive ([skip ci])"

    if ci_all_requested(msg, ref):
        eligible = sorted(h for h in active_hosts if h not in ci_excluded)
        return eligible, "Explicit [ci all] directive in commit subject (every CI-eligible active host)"

    match = re.search(r"\[ci[:\s]+([a-zA-Z0-9_,\s-]+)\]", msg, re.IGNORECASE)
    if match:
        requested = [h.strip() for h in match.group(1).split(",") if h.strip()]
        # `[ci all]` above stays active-only — a sweep must not brush dormant
        # configs. Naming a host is the opposite: it is a deliberate request, so
        # it is honoured for any host the flake still builds, `wip` and
        # `ci = false` included. Filtering this to active_hosts silently discarded
        # `[ci minyx]` (aarch64; then wip, now active with `ci = false` because its
        # sdImage/kernel are not cachix artifacts) and fell through to the anchor
        # host, so nothing ever warmed the Pi's closure.
        named = all_nix_hosts if all_nix_hosts else active_hosts
        valid = [h for h in requested if h in named]
        if valid:
            return valid, f"Explicit host directive in commit message: {', '.join(valid)}"

    return None, None


def dispatch_targets(host_input, active_hosts, all_nix_hosts):
    """`workflow_dispatch host=` — the one path that bypasses the diff entirely.

    Empty or `auto` is not a dispatch. `all` stays active-only: a sweep must not
    brush dormant configs. A named host is deliberate, so it is honoured for
    anything the flake still builds, `ci = false` included — that is how the Pi's
    aarch64 closure is rebuilt on purpose.
    """
    value = (host_input or "").strip()
    if not value or value.lower() == "auto":
        return None, None
    if value.lower() == "all":
        return sorted(list(active_hosts.keys())), "Explicit host=all dispatch (every active host)"
    requested = [h.strip() for h in value.split(",") if h.strip()]
    valid = [h for h in requested if h in all_nix_hosts]
    if not valid:
        return [], f"Dispatch named no host the flake builds: {value}"
    return valid, f"Explicit host dispatch: {', '.join(valid)}"


def anchor_targets(eligible_hosts, anchor_host="frieren"):
    """One anchor per runner shape, where a shape is what a runner proves.

    `(kind, arch)` is the shape a nixos or darwin host shares with its peers: the
    module graph behind `nixosConfigurations.<h>` is evaluated with that arch's
    pkgs, so one host proves the shape. `home` is per-host, because a standalone
    home configuration is one user's graph and carries no system layer another
    home entry can stand in for.
    """
    shapes = {}
    for name, info in eligible_hosts.items():
        shape = (info["kind"], info["arch"])
        if info["kind"] == "home":
            shape = shape + (name,)
        shapes.setdefault(shape, []).append(name)
    picked = set()
    for names in shapes.values():
        picked.add(anchor_host if anchor_host in names else sorted(names)[0])
    return picked


def analyze_changed_files(files, active_hosts, all_nix_hosts, ci_excluded, shared_strategy="anchor", anchor_host="frieren"):
    if not files:
        return [], "No files changed"

    host_regex = re.compile(r"^hosts/(?:([^/]+)/|([^/]+)\.nix$)")
    non_build_regexes = [re.compile(p) for p in NON_BUILD_PATTERNS]
    shared_regexes = [re.compile(p) for p in SHARED_NIX_PATTERNS]
    packaged_md_regexes = [re.compile(p) for p in PACKAGED_MD_PATTERNS]

    affected_hosts = set()
    skipped_policy = set()
    has_shared_changes = False

    for f in files:
        if any(r.search(f) for r in packaged_md_regexes):
            has_shared_changes = True
            continue

        if any(r.search(f) for r in non_build_regexes):
            continue

        m = host_regex.match(f)
        if m:
            host = m.group(1) or m.group(2)
            if host in active_hosts:
                if host in ci_excluded:
                    skipped_policy.add(host)
                else:
                    affected_hosts.add(host)
                continue
            elif host == "common":
                has_shared_changes = True
                continue
            elif host in all_nix_hosts:
                # Preserved host modified; ignore
                continue

        if any(r.search(f) for r in shared_regexes):
            has_shared_changes = True
            continue

        if f.endswith(".nix"):
            has_shared_changes = True

    if has_shared_changes:
        eligible_active = {h: i for h, i in active_hosts.items() if h not in ci_excluded}
        if shared_strategy == "all":
            return sorted(eligible_active), "Shared Nix modules modified (strategy: all CI-eligible active hosts)"
        elif shared_strategy == "none":
            return sorted(list(affected_hosts)), "Shared Nix modules modified (strategy: none; host-specific only)"
        else:
            targets = set(affected_hosts) | anchor_targets(eligible_active, anchor_host)
            shapes = sorted({(i["kind"], i["arch"]) for i in eligible_active.values()})
            rendered = ", ".join(f"{k}/{a}" for k, a in shapes)
            reason = f"Shared Nix modules modified (strategy: anchor; one host per runner shape [{rendered}])"
            # A kind the fleet has but no eligible host for is absent from the
            # matrix by inventory, not by neglect: name it, or the shape list reads
            # as if the fleet had no darwin host at all.
            dormant = sorted({i["kind"] for i in all_nix_hosts.values()} - {k for k, _ in shapes})
            if dormant:
                reason += f"; no CI-eligible host for kind: {', '.join(dormant)}"
            return sorted(targets), reason

    if affected_hosts:
        msg = f"Host-specific changes detected: {', '.join(sorted(affected_hosts))}"
        if skipped_policy:
            msg += f" (excluded per CI policy: {', '.join(sorted(skipped_policy))})"
        return sorted(list(affected_hosts)), msg

    if skipped_policy:
        return [], f"Changes detected for {', '.join(sorted(skipped_policy))}, but skipped per CI policy (ci = false in inventory.toml)"

    return [], "All modified files are documentation, metadata, or non-building assets"


def main():
    parser = argparse.ArgumentParser(description="Detect affected fleet hosts across all architectures for CI")
    parser.add_argument("--base", help="Git base ref (e.g. origin/main, HEAD~1)")
    parser.add_argument("--head", default="HEAD", help="Git head ref")
    parser.add_argument("--working-tree", action="store_true", help="Inspect local uncommitted changes")
    parser.add_argument("--files-from", help="Read the changed paths from this file instead of git")
    parser.add_argument("--inventory", help="Read the fleet from this inventory.toml instead of the repo's")
    parser.add_argument("--ref", help="Git ref the run is for (github.ref); `[ci all]` is honoured only on "
                                      + ", ".join(CI_ALL_REFS) + ". Omitted: any ref (local runs)")
    parser.add_argument("--commit-msg", help="Commit message to inspect for directives")
    parser.add_argument("--dispatch-host",
                        help="workflow_dispatch host= input: 'auto' (default), 'all', or comma-separated names")
    parser.add_argument("--shared-strategy", choices=["", "anchor", "all", "none"], default=None,
                        help="How to handle shared module changes (default: anchor, one host per runner shape)")
    parser.add_argument("--anchor-host", default="frieren", help="Preferred anchor for its own runner shape")
    parser.add_argument("--format", choices=["table", "json", "names"], default="table",
                        help="Output format (default: table)")
    parser.add_argument("--ci", action="store_true",
                        help="CI mode: outputs to GITHUB_OUTPUT and JSON")

    args = parser.parse_args()

    all_nix_hosts, active_hosts, ci_excluded = load_fleet_hosts(args.inventory)
    strategy = args.shared_strategy or "anchor"

    directed_hosts, directive_reason = dispatch_targets(args.dispatch_host, active_hosts, all_nix_hosts)
    if directed_hosts is None:
        commit_msg = args.commit_msg or get_commit_message()
        directed_hosts, directive_reason = parse_commit_directives(
            commit_msg, active_hosts, all_nix_hosts, ci_excluded=ci_excluded, ref=args.ref or None
        )

    if directed_hosts is not None:
        targets = directed_hosts
        reason = directive_reason
        files = []
    else:
        if args.files_from:
            files = read_file_list(args.files_from)
        else:
            files = get_changed_files(base=args.base, head=args.head, working_tree=args.working_tree)
        targets, reason = analyze_changed_files(
            files,
            active_hosts,
            all_nix_hosts=all_nix_hosts,
            ci_excluded=ci_excluded,
            shared_strategy=strategy,
            anchor_host=args.anchor_host,
        )

    has_machines = len(targets) > 0
    # all_nix_hosts, not active_hosts: an explicitly NAMED host is a deliberate
    # request and must reach a runner even when its status is wip/preserved or its
    # `ci = false`. It was filtered to active_hosts here, so `[ci minyx]` (aarch64)
    # produced an empty matrix, exited green, and warmed nothing — the reason the
    # Pi's closure never existed in any cache. The default sweep still selects from
    # active_hosts minus ci_excluded (above); this only makes naming a host mean
    # something.
    matrix_include = [all_nix_hosts[h] for h in targets if h in all_nix_hosts]
    matrix = {"include": matrix_include}

    if args.ci:
        gh_output = os.environ.get("GITHUB_OUTPUT")
        if gh_output and os.path.exists(gh_output):
            with open(gh_output, "a", encoding="utf-8") as f:
                f.write(f"has_machines={'true' if has_machines else 'false'}\n")
                f.write(f"affected_hosts={','.join(targets)}\n")
                f.write(f"matrix={json.dumps(matrix)}\n")
                f.write(f"reason={reason}\n")
        print(json.dumps({
            "has_machines": has_machines,
            "affected_hosts": targets,
            "matrix": matrix,
            "reason": reason,
        }, indent=2))
        return

    if args.format == "json":
        print(json.dumps({
            "has_machines": has_machines,
            "affected_hosts": targets,
            "ci_excluded_hosts": sorted(list(ci_excluded)),
            "matrix": matrix,
            "reason": reason,
            "changed_files_count": len(files),
        }, indent=2))
    elif args.format == "names":
        print(" ".join(targets))
    else:
        print("=== Multi-Architecture CI Affected Hosts Analysis ===")
        print(f"Reason: {reason}")
        print(f"Changed files inspected: {len(files)}")
        if matrix_include:
            print("\n🟢 Targets to build:")
            for item in matrix_include:
                print(f"  - {item['host']:<12} [{item['kind']:<6} | {item['arch']:<14}] -> runner: {item['os']:<16} ({item['attr']})")
        else:
            print("\n⚪ No hosts affected (CI build will be skipped).")

        excluded_active = [h for h in active_hosts if h in ci_excluded]
        if excluded_active:
            print(f"\nExcluded from CI by policy ({len(excluded_active)}):")
            print(f"  {', '.join(excluded_active)} (ci = false in inventory.toml)")

        untouched = [h for h in active_hosts if h not in targets and h not in ci_excluded]
        if untouched:
            print(f"\nUntouched active hosts ({len(untouched)}):")
            print(f"  {', '.join(untouched)}")


if __name__ == "__main__":
    main()
