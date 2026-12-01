#!/usr/bin/env python3
"""File the leads a browser sweep on vera turned up, through apps:scout.

`vera-lane.sh page` reads a JS-rendered board with agent-browser on vera; this
keeps the lane's roles, drops employers the record already holds, ranks what is
left, and (with --apply) writes the survivors through `apps:scout`, the lane's
one writer.

A company the fold does not recognise is a candidate, not a proof: the fold
drops legal suffixes, umlaut spellings and trailing city names, and
`apps:search -- <company>` is still what settles a name a sweep is unsure of.
Nothing here reads an ad, so every row it files carries a next action that
says so instead of a summary written from a listing.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[2]
LANE_SCRIPT = ROOT / "scripts/task/vera-lane.sh"
SCOUT_SCRIPT = ROOT / "scripts/task/apps-scout.sh"
DB_SCRIPT = ROOT / "scripts/task/apps-db.sh"

FAMILIES = ("devops", "sre", "platform", "infrastructure")
LANE = re.compile(
    r"\b(devops|dev-ops|sre|site reliability|platform (engineer|engineering)|"
    r"infrastructure|kubernetes|k8s|cloud (engineer|platform|operations)|"
    r"system(s)? (engineer|administrator)|systemadministrat\w*|sysadmin|linux)\b",
    re.I,
)
OFF_LANE = re.compile(
    r"\b(junior|praktik\w*|werkstudent\w*|intern(ship)?|ausbildung|azubi|"
    r"sales|vertrieb|sap|erp|support|helpdesk|recruiter|trainee)\b",
    re.I,
)
LEGAL = re.compile(
    r"\b(gmbh|mbh|ag|se|kg|kgaa|ohg|ug|gbr|inc|ltd|llc|plc|lp|bv|nv|srl|spa|"
    r"sarl|oy|ab|as|aps|group|gruppe|holding|co|company|corp|corporation)\b",
    re.I,
)
UMLAUT = str.maketrans({"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss",
                        "Ä": "ae", "Ö": "oe", "Ü": "ue"})
CITIES = (
    "berlin", "muenchen", "munich", "hamburg", "koeln", "cologne", "frankfurt",
    "stuttgart", "duesseldorf", "dusseldorf", "leipzig", "dresden", "hannover",
    "nuernberg", "nuremberg", "bremen", "essen", "dortmund", "karlsruhe",
    "freiburg", "mainz", "wiesbaden", "bonn", "muenster", "augsburg",
)


def fold(name: str) -> str:
    text = (name or "").translate(UMLAUT).lower()
    text = re.sub(r"[^a-z0-9 ]+", " ", text)
    words = [w for w in text.split() if w and not LEGAL.fullmatch(w)]
    words = [w for w in words if w not in CITIES]
    return " ".join(words)


def company_of(job: dict, page_url: str) -> str:
    """The employer the ATS URL names, because a board row often omits it."""
    named = (job.get("company") or "").strip()
    if named:
        return named
    parsed = urlparse(job.get("url") or "")
    host = parsed.netloc.lower()
    parts = [p for p in parsed.path.split("/") if p]
    if "greenhouse.io" in host and parts:
        return parts[0].replace("-", " ").title()
    if parts and (host.endswith("lever.co") or host.endswith("ashbyhq.com")):
        return parts[0].replace("-", " ").title()
    if host.endswith("personio.de") or host.endswith("personio.com"):
        return host.split(".")[0].replace("-", " ").title()
    if host.endswith("recruitee.com") and parts:
        return parts[0].replace("-", " ").title()
    return ""


LOCATION_TAIL = re.compile(
    r"\s+(?:San Francisco|New York City|New York|London|Berlin|Munich|Muenchen|"
    r"Hamburg|Amsterdam|Paris|Dublin|Zurich|Vienna|Remote[- ]Friendly|Remote|"
    r"United States|United Kingdom|Germany|Canada|Europe|EMEA)[,\s]+(?:[A-Z]{2}|"
    r"CA|NY|UK|US|USA|CAN|DEU|GBR|Europe|United States|United Kingdom|Germany|Canada)?\s*$"
)


def clean_title(title: str) -> str:
    """A Greenhouse cell reads 'Role City, ST'; the role is what is left."""
    stripped = LOCATION_TAIL.sub("", title).strip(" ,;-")
    return stripped if stripped and LANE.search(stripped) else title.strip()


def family_of(title: str) -> str:
    low = title.lower()
    if "sre" in low or "site reliability" in low:
        return "sre"
    if "platform" in low:
        return "platform"
    if "infrastructure" in low or "system" in low:
        return "infrastructure"
    return "devops"


def score_of(title: str) -> int:
    score = 2
    for word in ("senior", "staff", "principal", "lead", "kubernetes", "linux",
                 "nix", "terraform", "cloud", "sre"):
        if re.search(rf"\b{word}\b", title, re.I):
            score += 1
    return min(score, 9)


def held_companies(limit: int = 5000) -> list[str]:
    env = dict(os.environ, FORMAT="json", LIM=str(limit))
    out = subprocess.run(
        ["bash", str(DB_SCRIPT), "list"],
        capture_output=True, text=True, env=env, check=False,
    )
    if out.returncode != 0:
        raise SystemExit(f"vera-scout: the record did not answer: {out.stderr.strip()[:200]}")
    try:
        rows = json.loads(out.stdout or "[]")
    except json.JSONDecodeError:
        raise SystemExit("vera-scout: the record answered with something that is not JSON")
    return [row.get("company", "") for row in rows if row.get("company")]


def read_pages(urls: list[str]) -> list[dict]:
    out = subprocess.run(
        ["bash", str(LANE_SCRIPT), "page", *urls],
        capture_output=True, text=True, check=False,
    )
    if out.returncode != 0 and not out.stdout.strip():
        raise SystemExit(f"vera-scout: the browser lane failed: {out.stderr.strip()[:300]}")
    try:
        return json.loads(out.stdout)
    except json.JSONDecodeError:
        raise SystemExit("vera-scout: the lane printed something that is not page JSON")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--url", action="append", default=[], help="board or careers page to read on vera")
    ap.add_argument("--in", dest="pages", help="page JSON already read by `vera-lane.sh page`")
    ap.add_argument("--family", choices=FAMILIES, help="keep one family only")
    ap.add_argument("--sweep", help="cycle id written as the row's origin (default: today UTC)")
    ap.add_argument("--limit", type=int, default=15, help="survivors to keep")
    ap.add_argument("--hold", default=os.environ.get("VERA_HOLD", "2026-12-07"),
                    help="the date before which nothing is sent")
    ap.add_argument("--apply", action="store_true", help="file the survivors through apps:scout")
    ap.add_argument("--dry", action="store_true", help="print the plan and write nothing")
    args = ap.parse_args()

    if not args.url and not args.pages:
        ap.error("give --url or --in")
    sweep = args.sweep or datetime.now(timezone.utc).strftime("%Y-%m-%d")

    pages = read_pages(args.url) if args.url else json.loads(Path(args.pages).read_text())
    held = {fold(c) for c in held_companies()}
    held |= {fold(c.split()[0]) for c in held_companies() if c and len(c.split()) > 1}

    seen: set[str] = set()
    rows: list[dict] = []
    dropped: list[tuple[str, str]] = []
    for page in pages:
        for job in page.get("jobs", []):
            title = clean_title((job.get("title") or "").strip())
            company = company_of(job, page.get("url", ""))
            url = (job.get("url") or "").strip()
            if not title or not company or not url:
                dropped.append((company or url or "?", "no title, employer or url"))
                continue
            if not LANE.search(title):
                dropped.append((company, f"out of lane: {title}"))
                continue
            if OFF_LANE.search(title):
                dropped.append((company, f"off lane: {title}"))
                continue
            key = fold(company)
            if not key:
                dropped.append((company, "employer folds to nothing"))
                continue
            if key in held:
                dropped.append((company, "the record already holds the employer"))
                continue
            if key in seen:
                dropped.append((company, "second posting at the same employer"))
                continue
            family = family_of(title)
            if args.family and family != args.family:
                continue
            seen.add(key)
            rows.append({
                "company": company,
                "role": title,
                "url": url,
                "family": family,
                "score": score_of(title),
                "board": page.get("url", ""),
            })

    rows.sort(key=lambda r: (-r["score"], r["company"].lower()))
    rows = rows[: args.limit]

    print(f"[{len(rows)}]{{score,family,company,role,url}}")
    for row in rows:
        print(f"  {row['score']},{row['family']},{row['company']},{row['role']},{row['url']}")

    if dropped:
        print(f"[{len(dropped)}]{{employer,why}}:")
        for company, why in dropped[: 30]:
            print(f"  {company},{why}")

    if not args.apply:
        print(f"sweep\t{sweep}\napply\tno (pass --apply to file {len(rows)} rows)")
        return 0
    if args.dry:
        print(f"sweep\t{sweep}\napply\tdry")
        return 0

    failed = 0
    for row in rows:
        summary = f"{row['board']} listing read by the vera browser lane; the ad itself is unread"
        next_action = (
            f"read the ad in the browser on vera (vera-lane.sh jd {row['family']}-{fold(row['company']).replace(' ', '-')} {row['url']}) "
            f"from {args.hold}, then build the packet"
        )
        cmd = [
            "bash", str(SCOUT_SCRIPT),
            "--family", row["family"],
            "--company", row["company"],
            "--role", row["role"],
            "--summary", summary,
            "--url", row["url"],
            "--sweep", sweep,
            "--next-action", next_action,
        ]
        out = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if out.returncode != 0:
            failed += 1
            print(f"refused\t{row['company']}\t{out.stderr.strip()[:160]}", file=sys.stderr)
        else:
            print(f"filed\t{row['company']}\t{row['family']}")
    print(f"sweep\t{sweep}\nfiled\t{len(rows) - failed}\nrefused\t{failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
