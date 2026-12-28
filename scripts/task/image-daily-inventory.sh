#!/usr/bin/env bash
# image-daily-inventory.sh — inventory-driven image queue, read-only and dry by default.
#
# The queue is derived from truth rather than typed by hand:
#   - blog SEO banners: posts under BLOG_POSTS_DIR that have no blog/ row
#   - repo banners and logos: repos in inventory.toml [repos.*]
#   - wallpapers: filler only, spent after every primary item is planned
#
# Every planned item carries the One Working Part visual system and one prompt.
# This command never calls cpg, Cloudinary, Seedream or the generator.
#
# Usage: image-daily.sh inventory [plan|--json|--check]
# Exit: 0 plan/check ok, 1 invalid inventory or missing truth, 2 usage.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export IMAGE_DAILY_NO_BRIEFS=1
# shellcheck source=image-daily-lib.sh
source "$here/image-daily-lib.sh"
export IMAGES_ROOT

cmd_inventory() {
  need jq python3
  local mode=${1:---plan}
  case $mode in
    --plan | plan | --json | json | --check | check) ;;
    *) die "inventory: usage: inventory [--plan|--json|--check]" ;;
  esac
  python3 - "$mode" <<'PY'
import datetime
import glob
import json
import os
import re
import sys
import tomllib

mode = sys.argv[1]
repo = os.environ["REPO"]
root = os.environ.get("IMAGES_ROOT", "")
inv_path = os.environ.get("INVENTORY_JSON", os.path.join(repo, "scripts/task/image-daily-inventory.json"))
toml_path = os.environ.get("INVENTORY_TOML", os.path.join(repo, "inventory.toml"))

def fail(msg, code=1):
    print(f"image-daily: inventory: {msg}", file=sys.stderr)
    raise SystemExit(code)

try:
    inv = json.load(open(inv_path))
except Exception as e:
    fail(f"cannot read {inv_path}: {e}")

errors = []
if inv.get("version") != 1:
    errors.append("version must be 1")
vs = inv.get("visual_system", {})
if vs.get("name") != "one-working-part":
    errors.append("visual_system.name must be one-working-part")
if not vs.get("rules") or not vs.get("negative") or not vs.get("style_tail"):
    errors.append("visual_system needs rules, negative and style_tail")
pace = inv.get("pacing", {})
if pace.get("interval_seconds") != 195:
    errors.append("pacing.interval_seconds must be 195")
if pace.get("max_per_hour") != 18:
    errors.append("pacing.max_per_hour must be 18")
batch = inv.get("batch", {})
if batch.get("size") != 20:
    errors.append("batch.size must be 20")
if batch.get("per_day") != 5:
    errors.append("batch.per_day must be 5")
reserve = inv.get("reserve", {})
if reserve.get("mode") != "rolling-share":
    errors.append("reserve.mode must be rolling-share")
if reserve.get("slots") != 4 or reserve.get("slot_reserves") != [0, 0, 0, 10]:
    errors.append("reserve must be 4 slots with slot_reserves [0, 0, 0, 10]")
if len(reserve.get("slot_times", [])) != reserve.get("slots"):
    errors.append("reserve.slot_times must match reserve.slots")
lanes = inv.get("lanes", [])
if not lanes:
    errors.append("lanes is empty")
prios = [l.get("priority") for l in lanes]
if prios != sorted(prios):
    errors.append("lanes must be ordered by ascending priority")
seen_filler = False
for l in lanes:
    if l.get("filler"):
        seen_filler = True
    elif seen_filler:
        errors.append("a non-filler lane appears after a filler lane")
    for k in ("key", "priority", "lane", "size", "target", "template"):
        if k not in l:
            errors.append(f"lane missing {k}")
if errors:
    if mode in ("--check", "check"):
        for e in errors:
            print(f"FAIL inventory: {e}", file=sys.stderr)
        raise SystemExit(1)
    fail("; ".join(errors))

if mode in ("--check", "check"):
    print("PASS inventory: schema, one-working-part, 195s pacing, 20x5 batch, reserve [0,0,0,10]")
    raise SystemExit(0)

# urls.tsv is the served truth; if it is absent, every inventory item is missing.
rows = set()
urls = os.environ.get("URLS_TSV") or (os.path.join(root, "published/urls.tsv") if root else "")
if urls and os.path.isfile(urls):
    with open(urls, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if line.strip():
                rows.add(line.split("\t", 1)[0])

# Blog posts: slug is the filename without date prefix and .md.
blog_dir = os.path.expanduser(os.environ.get("BLOG_POSTS_DIR") or inv["sources"]["blog_posts_dir"])
blog_items = []
if os.path.isdir(blog_dir):
    for p in sorted(glob.glob(os.path.join(blog_dir, "*.md"))):
        name = os.path.basename(p)[:-3]
        slug = re.sub(r"^\d{4}-\d{2}-\d{2}-", "", name)
        if any(r.startswith("blog/") and slug in r for r in rows):
            continue
        title = slug.replace("-", " ").replace("_", " ").strip()
        try:
            with open(p, encoding="utf-8", errors="replace") as fh:
                text = fh.read()
            m = re.search(r"^title:\s*[\"']?(.+?)[\"']?\s*$", text, re.M)
            if m:
                title = m.group(1)
        except OSError:
            pass
        lane = next((l for l in lanes if l["key"] == "blog_seo_banner"), None)
        if not lane:
            continue
        blog_items.append({
            "id": f"blog-{slug}",
            "kind": lane["key"],
            "priority": lane["priority"],
            "lane": lane["lane"],
            "target": lane["target"].replace("<slug>", slug),
            "size": lane["size"],
            "filler": False,
            "source": "blog_post",
            "source_ref": os.path.basename(p),
            "prompt": lane["template"].format(title=title),
        })

# Repos: every [repos.*] entry in inventory.toml gets a banner and a logo.
repo_items = []
try:
    inv_toml = tomllib.load(open(toml_path, "rb"))
except Exception as e:
    fail(f"cannot parse {toml_path}: {e}")
repos = inv_toml.get("repos", {})
def repo_purpose(name, r):
    notes = r.get("notes") or []
    text = notes[0] if notes else (r.get("authoring") or r.get("deploy") or name)
    text = re.sub(r"[`*_]", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    return text.split(". ")[0][:140]
ordered = sorted(repos.items(), key=lambda kv: (0 if kv[1].get("status") == "active" else 1, kv[0]))
for key, r in ordered:
    purpose = repo_purpose(key, r)
    for l in lanes:
        if l["source"] != "repos":
            continue
        if any(row.startswith(l["target"].replace("<name>", key)) for row in rows):
            continue
        repo_items.append({
            "id": f"{l['key'].replace('_', '-')}-{key}",
            "kind": l["key"],
            "priority": l["priority"],
            "lane": l["lane"],
            "target": l["target"].replace("<name>", key),
            "size": l["size"],
            "filler": False,
            "source": "repo",
            "source_ref": f"inventory.toml#repos.{key}",
            "prompt": l["template"].format(name=key, purpose=purpose),
        })
repo_items.sort(key=lambda x: (x["priority"], x["id"]))

queue = blog_items + repo_items
filler = next((l for l in lanes if l.get("filler")), None)
day = datetime.date.today().isoformat()
allowance = int(os.environ.get("ALLOWANCE", "100") or "100")
day_cap = max(0, min(allowance, batch["size"] * batch["per_day"]) - sum(reserve["slot_reserves"]))
filler_slots = max(0, day_cap - len(queue))
wall = []
if filler and filler_slots:
    wall = [{
        "id": f"wallpaper-filler-{i:02d}",
        "kind": filler["key"],
        "priority": filler["priority"],
        "lane": filler["lane"],
        "target": filler["target"],
        "size": filler["size"],
        "filler": True,
        "source": "wall_briefs",
        "source_ref": "next due wall brief (filler)",
        "prompt": filler["template"].format(prompt="next due wall brief, rendered under the One Working Part visual system"),
    } for i in range(1, filler_slots + 1)]

out = {
    "day": day,
    "visual_system": vs["name"],
    "policy": {
        "interval_seconds": pace["interval_seconds"],
        "batch_size": batch["size"],
        "batches_per_day": batch["per_day"],
        "slots": reserve["slots"],
        "slot_reserves": reserve["slot_reserves"],
        "reserve_mode": reserve["mode"],
        "allowance_assumed": allowance,
        "day_cap": day_cap,
        "reserve_held": sum(reserve["slot_reserves"]),
    },
    "blog_posts_dir": blog_dir,
    "urls_tsv": urls,
    "primary_count": len(queue),
    "primary": queue,
    "filler_count": len(wall),
    "filler": wall,
    "queue": queue + wall,
}
if mode in ("--json", "json"):
    print(json.dumps(out, indent=2))
    raise SystemExit(0)

print(f"{day}  visual={vs['name']}  allowance={allowance}  cap={day_cap}  reserve={sum(reserve['slot_reserves'])}")
print(f"  primary missing: {len(queue)}  (blog {len(blog_items)}, repo {len(repo_items)})")
for item in queue[:20]:
    print(f"    [{item['priority']}] {item['id']:<48} -> {item['target']} ({item['size']})")
if len(queue) > 20:
    print(f"    ... {len(queue) - 20} more primary item(s)")
print(f"  filler: {len(wall)} wallpaper slot(s) after primary (filler only, never primary)")
if not os.path.isdir(blog_dir):
    print(f"  note: blog checkout not found at {blog_dir}; blog banners not enumerable on this host")
PY
}

cmd_inventory "$@"
