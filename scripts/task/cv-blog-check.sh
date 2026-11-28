#!/usr/bin/env bash
# scripts/task/cv-blog-check.sh — the is-a.dev site publishes this build's CVs,
# and its `/cv/` page links every one of them.
#
# The CVs are built here (`.#sites.matt-site`) and copied into the blog
# checkout's `assets/files/`, so two sites share one set of PDFs and the drift is
# always the same shape: the anchor survives while the file behind it is a build
# behind, or a CV is added here and never linked there.
#
# Two assertions, both about the CVs and nothing else:
#   - every PDF the checkout publishes hashes equal to the artifact this tree
#     built, so "linked" cannot be satisfied by an older copy;
#   - every PDF this tree builds is published by the checkout at all, because the
#     published set is the only thing the loop above can see. Without this, a new
#     variant is invisible: nothing is stale, nothing is unlinked, gate green.
#   - inside the built `_site`, every published CV is the target of an anchor, that
#     anchor carries `download` (GitHub Pages serves a PDF inline without it), and
#     the href resolves to a file.
#
# It does NOT re-walk the whole blog. The blog's own CI runs `htmlproofer _site`,
# which is the link sweep that understands Jekyll's directory indexes and Liquid
# templates; this repo's walker is shaped for the Nix sites and would report the
# theme's `{url}` search templates as dead links.
#
# Env: BLOG_REPO (default ~/Documents/shaoyanji.is-a.dev), ARTIFACT (default
# /tmp/matt-site), SITE (a caller's build; default: this commit's, built into a
# temp dir by `blog-build.sh`), REQUIRED (default "cv.pdf cv-de.pdf"). The
# checkout's `_site` is deliberately not the default: it is whichever build was
# last run there, so reading it lets a stale render satisfy the gate.
#
# EXIT
#   0  every published CV is this build, linked, with its target present
#   1  drift: a CV unpublished, stale, unlinked, navigating instead of
#      downloading, or pointing at nothing
#   2  cannot tell: no artifact, no checkout, or no `_site` to read
set -uo pipefail

BLOG_REPO="${BLOG_REPO:-$HOME/Documents/shaoyanji.is-a.dev}"
ARTIFACT="${ARTIFACT:-/tmp/matt-site}"
files="$BLOG_REPO/assets/files"
REQUIRED="${REQUIRED:-cv.pdf cv-de.pdf}"

tmp=""
if [ -n "${SITE:-}" ]; then
  site=$SITE
else
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  site=$tmp/_site
fi

[ -d "$ARTIFACT" ] || {
  echo "cv-blog-check: no artifact at $ARTIFACT — run task matt:build first" >&2
  exit 2
}
# The comparison is blog copy against this artifact, so the artifact has to be
# this tree's build or the verdict is about a past tree.
COPIES="$ARTIFACT=.#sites.matt-site" bash "$(dirname "${BASH_SOURCE[0]}")/site-copies-check.sh" || {
  echo "cv-blog-check: $ARTIFACT is not this tree's build — run task matt:build" >&2
  exit 2
}
[ -d "$files" ] || {
  echo "cv-blog-check: $files missing (BLOG_REPO names the checkout)" >&2
  exit 2
}
if [ -z "${SITE:-}" ]; then
  bash "$(dirname "${BASH_SOURCE[0]}")/blog-build.sh" "$site" || {
    echo "cv-blog-check: the blog checkout did not build" >&2
    exit 2
  }
fi
[ -d "$site" ] || {
  echo "cv-blog-check: $site is not a build directory" >&2
  exit 2
}

python3 - "$site" "$files" "$ARTIFACT" "$REQUIRED" <<'PY'
import hashlib
import os
import posixpath
import re
import sys

site, files, artifact, required = sys.argv[1:5]
required = required.split()
HTML = re.compile(r"\.html?$", re.I)
# Every value form HTML allows — double-quoted, single-quoted, bare — because a
# value this cannot read is an anchor it reports as absent. The lookbehind keeps
# `data-href` from counting as an href.
ATTR = re.compile(
    r"""(?<![\w-])(href|src)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'`=<>]+))""",
    re.I | re.S,
)
# A quoted value may hold `>` (`title="CV > more"`), so the first `>` in a tag is
# not the end of it: a pattern that stopped there never read the attributes after
# it, and a real `download` was reported missing.
ANCHOR = re.compile(r"""<a\b(?:"[^"]*"|'[^']*'|[^>"'])*>""", re.I)


def attribute_values(text, names):
    for name, double, single, bare in ATTR.findall(text):
        if name.lower() in names:
            yield double or single or bare


def anchor_href(tag):
    for name, double, single, bare in ATTR.findall(tag):
        if name.lower() == "href":
            return double or single or bare
    return None
HAS_DOWNLOAD = re.compile(r"(?<![-_\w])download(?![\w-])", re.I)


def has_download(tag):
    """The attribute itself, not the word anywhere in the tag.

    `title="Download the CV"` carries no `download`, and a grep over the raw tag
    matched it, so an anchor that navigates passed the leg that exists to catch
    exactly that. Attribute values are removed before the name is matched.
    """
    outside = re.sub(r"""("[^"]*"|'[^']*')""", '""', tag)
    return HAS_DOWNLOAD.search(outside) is not None


def digest(path):
    with open(path, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


def resolve(target):
    """What GitHub Pages serves for a path: a file, `x.html`, or `x/index.html`."""
    path = target.lstrip("/")
    if path == "":
        return os.path.isfile(os.path.join(site, "index.html"))
    return (
        os.path.isfile(os.path.join(site, path))
        or os.path.isfile(os.path.join(site, path + ".html"))
        or os.path.isfile(os.path.join(site, path, "index.html"))
    )


published = sorted(f for f in os.listdir(files) if f.lower().endswith(".pdf"))
problems = []

missing = [name for name in required if name not in published]
for name in missing:
    problems.append(f"{name} is required but the checkout does not publish it")

for name in published:
    built = os.path.join(artifact, name)
    if not os.path.isfile(built):
        problems.append(f"{name} is published by the blog but this build does not produce it")
        continue
    got, want = digest(os.path.join(files, name)), digest(built)
    if got != want:
        problems.append(
            f"{name} is a different build: published {got[:12]}, artifact {want[:12]}"
        )

# The other direction. `published` comes from the checkout, so a CV added to the
# build and never copied there leaves no trace in any loop above.
for base, _, names in os.walk(artifact):
    for name in sorted(names):
        if not name.lower().endswith(".pdf") or name in published:
            continue
        problems.append(
            f"{name} is built here but the checkout does not publish it "
            f"(copy into {files} and link it from the CV page)"
        )

linked = {}
anchors = []
for base, _, names in os.walk(site):
    for name in sorted(names):
        if not HTML.search(name):
            continue
        path = os.path.join(base, name)
        rel = os.path.relpath(path, site)
        here = "/" + posixpath.dirname(rel)
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        for raw in attribute_values(text, ("href", "src")):
            href = raw.strip()
            if not href or href.startswith(("#", "mailto:", "data:", "tel:", "javascript:")):
                continue
            if re.match(r"^[a-z][a-z0-9+.-]*://", href, re.I):
                continue
            bare = href.split("#")[0].split("?")[0]
            # A `{url}` is a Liquid/JS placeholder the theme substitutes at
            # runtime, not a link this artifact promises to serve.
            if not bare or "{" in bare or "}" in bare:
                continue
            target = bare if bare.startswith("/") else posixpath.join(here, bare)
            linked.setdefault(posixpath.normpath(target), set()).add(rel)
        for tag in ANCHOR.findall(text):
            href = anchor_href(tag)
            if href is None:
                continue
            if not href.lower().split("#")[0].split("?")[0].endswith(".pdf"):
                continue
            anchors.append((rel, href, has_download(tag)))

for name in published:
    target = "/assets/files/" + name
    pages = linked.get(target)
    if not pages:
        problems.append(f"no page links {name}")
        continue
    if not resolve(target):
        problems.append(f"{name} is linked from {sorted(pages)[0]} but {target} is not in the artifact")
    if not any(a[1].split("#")[0].split("?")[0].endswith("/" + name) and a[2] for a in anchors):
        problems.append(f"{name} has no anchor carrying download (the click would navigate)")

if problems:
    for line in problems:
        print(f"FAIL {line}")
    print(f"cv-blog-check: {len(problems)} problem(s) across {len(published)} published CV(s)")
    sys.exit(1)

print(
    f"cv-blog-check: {len(published)} published CV(s) match this build and are linked "
    f"from {site} ({', '.join(published)})"
)
PY
exit $?
