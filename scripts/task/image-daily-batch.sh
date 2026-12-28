#!/usr/bin/env bash
# image-daily-batch.sh — 20x5 batch shape, 195s burst pacing and reserve rules.
#
# plan (default): dry-run schedule over the inventory queue. No generation.
# check:          bounded pass/fail gate over the shape and reserve rules.
# pace:           seconds until the next plate is allowed by the 195s cadence
#                 (reads the ledger's last ts unless LAST_TS is set). WAIT=1 sleeps.
#
# Usage: image-daily.sh batch [plan|check|pace]
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export IMAGE_DAILY_NO_BRIEFS=1
# shellcheck source=image-daily-lib.sh
source "$here/image-daily-lib.sh"

cmd_batch() {
  need jq python3
  local mode=${1:-plan}
  case $mode in
    plan | --plan | check | --check) ;;
    pace)
      local interval=195 wait last=${LAST_TS:-} now=${NOW_EPOCH:-}
      if [ -z "$last" ] && [ -f "$LEDGER" ]; then
        last=$(tail -1 "$LEDGER" | jq -r '.ts // empty' 2>/dev/null || true)
      fi
      [ -n "$now" ] || now=$(date -u +%s)
      if [ -z "$last" ]; then printf '0\n'; return 0; fi
      local last_epoch
      last_epoch=$(date -u -d "$last" +%s 2>/dev/null || printf 0)
      wait=$((interval - (now - last_epoch)))
      [ "$wait" -lt 0 ] && wait=0
      if [ "${WAIT:-0}" = "1" ] && [ "$wait" -gt 0 ]; then sleep "$wait"; fi
      printf '%s\n' "$wait"
      return 0
      ;;
    *) die "batch: usage: batch [plan|check|pace]" ;;
  esac
  python3 - "$mode" <<'PY'
import datetime
import json
import os
import subprocess
import sys

mode = sys.argv[1]
repo = os.environ["REPO"]
root = os.environ.get("IMAGES_ROOT", "")
inv_path = os.environ.get("INVENTORY_JSON", os.path.join(repo, "scripts/task/image-daily-inventory.json"))

def fail(msg):
    print(f"image-daily: batch: {msg}", file=sys.stderr)
    raise SystemExit(1)

try:
    inv = json.load(open(inv_path))
except Exception as e:
    fail(f"cannot read {inv_path}: {e}")

envi = dict(os.environ)
proc = subprocess.run(
    ["bash", os.path.join(repo, "scripts/task/image-daily.sh"), "inventory", "--json"],
    capture_output=True, text=True, env=envi,
)
if proc.returncode != 0:
    sys.stderr.write(proc.stderr)
    raise SystemExit(proc.returncode)
queue_doc = json.loads(proc.stdout)
queue = queue_doc["queue"]

interval = inv["pacing"]["interval_seconds"]
bsize = inv["batch"]["size"]
bday = inv["batch"]["per_day"]
reserve = inv["reserve"]
slot_times = reserve["slot_times"]
slot_reserves = reserve["slot_reserves"]
slots = reserve["slots"]

errors = []
if interval != 195:
    errors.append(f"interval is {interval}, want 195")
if bsize != 20:
    errors.append(f"batch.size is {bsize}, want 20")
if bday != 5:
    errors.append(f"batch.per_day is {bday}, want 5")
if slots != 4 or slot_reserves != [0, 0, 0, 10]:
    errors.append(f"reserve is slots={slots} {slot_reserves}, want 4 [0,0,0,10]")

allowance = int(os.environ.get("ALLOWANCE", "100") or "100")
reserve_total = sum(slot_reserves)
day_cap = max(0, min(allowance, bsize * bday) - reserve_total)
items = queue[:day_cap]

# Slot allocation mirrors the slot wrapper: rolling share = ceil(left / slots_left),
# clamped to one batch of 20; the slot's reserve is held back inside its share.
left = allowance
slots_plan = []
batches = []
pos = 0
for idx, at_s in enumerate(slot_times, start=1):
    slots_left = slots - idx + 1
    share = (left + slots_left - 1) // slots_left if left > 0 else 0
    slot_res = slot_reserves[idx - 1]
    if idx < slots:
        usable = max(0, min(share, bsize, left))
    else:
        # The final slot takes the rest of the day's batches, never crossing the reserve.
        remaining_batches = max(0, bday - len(batches))
        usable = max(0, min(left - slot_res, bsize * remaining_batches))
    slot_items = items[pos:pos + usable]
    pos += len(slot_items)
    left -= len(slot_items)
    hh, mm = (int(x) for x in at_s.split(":"))
    start = hh * 3600 + mm * 60
    slot_batches = []
    cursor = start
    for i in range(0, len(slot_items), bsize):
        chunk = slot_items[i:i + bsize]
        b = {"slot": idx, "slot_time": at_s, "batch": i // bsize + 1,
             "start_offset_seconds": cursor - start,
             "start_clock": f"{(cursor // 3600) % 24:02d}:{(cursor % 3600) // 60:02d}",
             "items": chunk}
        slot_batches.append(b)
        batches.append(b)
        cursor += len(chunk) * interval
    slots_plan.append({
        "slot": idx, "at": at_s, "share": share, "reserve": slot_res,
        "spent": len(slot_items), "batch_count": len(slot_batches),
        "end_clock": f"{(cursor // 3600) % 24:02d}:{(cursor % 3600) // 60:02d}",
    })

spent = len(items)
held = allowance - spent if allowance <= bsize * bday else reserve_total
if allowance > bsize * bday:
    held = reserve_total
if spent + reserve_total > allowance and allowance >= reserve_total:
    errors.append(f"planned {spent} plus reserve {reserve_total} exceeds allowance {allowance}")
if held < reserve_total and allowance >= reserve_total:
    errors.append(f"reserve not held: held {held}, want at least {reserve_total}")
if spent > day_cap:
    errors.append(f"planned {spent} exceeds day cap {day_cap}")
for b in batches:
    if len(b["items"]) > bsize:
        errors.append(f"batch {b['slot']}.{b['batch']} has {len(b['items'])} items > {bsize}")
if len(batches) > bday:
    errors.append(f"{len(batches)} batches exceed per-day {bday}")
# Filler must be last and only after every primary item in the plan.
seen_filler = False
for item in items:
    if item.get("filler"):
        seen_filler = True
        if not item["id"].startswith("wallpaper-filler-"):
            errors.append(f"non-wallpaper filler item {item['id']}")
    elif seen_filler:
        errors.append(f"primary item {item['id']} appears after filler")
# No primary item may be skipped in favour of filler by priority order.
prios = [item["priority"] for item in items]
if prios != sorted(prios):
    errors.append("planned queue is not priority-ordered")

out = {
    "day": queue_doc["day"],
    "visual_system": queue_doc["visual_system"],
    "dry_run": True,
    "interval_seconds": interval,
    "max_per_hour": inv["pacing"]["max_per_hour"],
    "batch_size": bsize,
    "batches_per_day": bday,
    "allowance_assumed": allowance,
    "day_cap": day_cap,
    "reserve_held": held,
    "spent": spent,
    "primary_planned": sum(1 for i in items if not i.get("filler")),
    "filler_planned": sum(1 for i in items if i.get("filler")),
    "slots": slots_plan,
    "batches": batches,
    "errors": errors,
}

if mode in ("check", "--check"):
    if errors:
        for e in errors:
            print(f"FAIL batch: {e}", file=sys.stderr)
        raise SystemExit(1)
    print(f"PASS batch: {len(batches)} batch(es) x <= {bsize}, {interval}s pacing, reserve {held} held, {spent} planned, filler last")
    raise SystemExit(0)

if errors:
    for e in errors:
        print(f"image-daily: batch: {e}", file=sys.stderr)
    raise SystemExit(1)

if os.environ.get("FORMAT") == "json" or "--json" in os.environ.get("BATCH_FLAGS", ""):
    print(json.dumps(out, indent=2))
    raise SystemExit(0)

print(f"{out['day']}  DRY RUN (nothing generated)  visual={out['visual_system']}")
print(f"  shape: {bday} batches of <= {bsize}, pacing {interval}s ({out['max_per_hour']}/h)")
print(f"  allowance assumed {allowance}, cap {day_cap}, planned {spent} (primary {out['primary_planned']}, filler {out['filler_planned']}), reserve held {held}")
for s in slots_plan:
    print(f"  slot {s['slot']} at {s['at']}  share {s['share']}  reserve {s['reserve']}  spent {s['spent']}  batches {s['batch_count']}  end {s['end_clock']}")
for b in batches:
    names = ", ".join(i["id"] for i in b["items"][:3])
    if len(b["items"]) > 3:
        names += f", ... ({len(b['items'])})"
    print(f"    slot {b['slot']} batch {b['batch']} start {b['start_clock']} (+{b['start_offset_seconds']}s): {names}")
PY
}

cmd_batch "$@"
