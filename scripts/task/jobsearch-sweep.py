#!/usr/bin/env python3
"""Sweep six boards for in-lane leads, dedupe against the record, rank, emit JSON.

Reads nothing from the repo and writes nothing to the archive: it is the fetch,
filter and rank half of `apps:sweep:pipeline`, and the only network it touches is
the boards plus `gh api` when --gh is passed. The held list is an argument
because the record lives in Postgres on delphi, not here.

Two rules are why this exists rather than an ad-hoc script per sweep:

  * a held employer is not a lead — the name normaliser strips legal suffixes,
    feed mojibake and the city Stepstone glues onto the employer, because a
    duplicate row is the failure `apps:add` exists to refuse;
  * an unverifiable employer name is not a lead either — a truncated name is
    reported under `rejected` with its reason instead of being filed, since a
    guessed name never matches the next sweep.

The pass also prints one row per board — cards read, in-lane cards, fresh cards
inside the age window, cards a held employer already covers, postings that
became new candidates — because a single total per stage let Stepstone's 61
unnamed cards and berlinstartupjobs' broken separator read as flat markets.

Stepstone's bot wall is JavaScript, so when it answers instead of cards the same
URL goes to a local headless browser named by JOBSEARCH_BROWSER (a command
prefix, default `agent-browser`; empty disables it). Without that binary the
board is reported walled exactly as before — never read.
"""

from __future__ import annotations

import argparse
import contextlib
import html
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from collections import Counter
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from urllib.parse import quote

UA = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131 Safari/537.36"
)

# Stepstone answers an anonymous fetch with a JavaScript challenge instead of
# cards, and only a real browser clears it (measured 2026-12-12: the same page
# reads 25 cards in headless Chromium, while every header, referer and cookie
# combination leaves the 1.8 KB challenge page). The value is a command prefix,
# not a path, because the CLI arrives inside `nix shell` on the hosts that keep
# it out of the profile; an empty value turns the fallback off.
BROWSER_CMD = os.environ.get("JOBSEARCH_BROWSER", "agent-browser")
BROWSER_SETTLE = 4.0
STEPSTONE_QUERIES = "devops,platform,sre,cloud,infrastructure,kubernetes"
STEPSTONE_CITIES = "Berlin,Muenchen,Hamburg,Koeln"
STEPSTONE_DEPTH = 2

LANE = re.compile(
    r"(devops|dev[ -]ops|\bsre\b|site[ -]reliab|platform[ -]?(engineer|infra|operations)"
    r"|infrastructure[ -]?(engineer|operations|specialist|architect)"
    r"|cloud[ -]?(platform|engineer|infrastructure|operations|native)"
    r"|kubernetes|\bk8s\b|linux[ -](engineer|administrator|systems)|openshift)",
    re.I,
)
OUT = re.compile(
    r"(duales studium|studium|hochschule|embedded|softwareentwickler|software developer"
    r"|backend|frontend|fullstack|support|kundensupport|sales|vertrieb|\berp\b|\bsap\b"
    r"|datev|windows|m365|sharepoint|citrix|helpdesk|first[ -]level|werkstudent"
    r"|praktik|ausbildung|trainee|elektro|maschinenbau|mechanical|bauwesen|junior"
    # `Intern` and `Internship` reached the record on sweep 2026-11-26d, and a
    # cloud product-manager ad and a freelance mandate came with them: the board
    # matched on `Platform` and `DevOps`, the lane is engineering employment.
    r"|\bintern\b|\binternship\b|working student|product manager|freelance)",
    re.I,
)
AGENCY = re.compile(
    r"(consult|beratung|recruit|personalberatung|staffing|systemhaus"
    r"|managed services|outsourcing|dienstleist)",
    re.I,
)
BAD_LOC = re.compile(
    r"(us only|usa only|united states only|americas|asia|india|philippines"
    r"|canada only|latam|africa|australia|new zealand|japan|china)",
    re.I,
)
GOOD_LOC = re.compile(
    r"(germany|deutschland|berlin|munich|münchen|hamburg|stuttgart|köln|koeln"
    r"|frankfurt|düsseldorf|duesseldorf|leipzig|dresden|nürnberg|nuernberg"
    r"|karlsruhe|bremen|essen|hannover|bonn|mannheim|augsburg|wien|vienna|graz"
    r"|linz|zürich|zurich|basel|bern|europe|emea|anywhere|worldwide|remote)",
    re.I,
)
# A name the card markup truncated: a bare legal suffix, a leading city token, or
# a fragment that starts mid-word. Filing one poisons the dedupe forever.
TRUNCATED = re.compile(
    r"^(und|main|neuss|ismaning|center|development center|infrastructure|technology"
    r"|international services|migration|reliability)\b",
    re.I,
)
FEED_MOJIBAKE = {"Wrttemberg": "Württemberg", "Allgaeuer": "Allgäuer", "Muenchingen": "Münchingen"}

# Stepstone prints the city beside the employer ("Berlin Upvest GmbH") and its
# slug repeats the pair (…-Berlin-Upvest-GmbH--123-inline). A city word is not
# part of a company name: left in, it folds to a key the record does not hold, and
# sweep 2026-11-26c filed `Berlin Upvest GmbH`, `Porz plusserver gmbh` and
# `Lohne Rosenxt Group` as leads for three employers that were already tracked.
# Folded spellings only (umlauts expanded, no punctuation), because the token
# arrives as the board spelled it.
PLACES = frozenset(
    """
    berlin hamburg muenchen munich koeln cologne frankfurt stuttgart duesseldorf
    leipzig dresden nuernberg nurnberg hannover bremen essen dortmund bonn
    mannheim augsburg karlsruhe wiesbaden muenster kiel freiburg mainz erfurt
    potsdam rostock kassel saarbruecken ludwigshafen oldenburg osnabrueck
    leverkusen darmstadt heidelberg regensburg wuerzburg ingolstadt ulm aachen
    moenchengladbach krefeld duisburg bochum wuppertal bielefeld gelsenkirchen
    porz lohne ismaning neuss neubiberg garching unterschleissheim
    wien vienna graz linz salzburg innsbruck zuerich zurich basel bern genf
    geneva lausanne luzern
    """.split()
)


def fold_place(text: str) -> str:
    """The spelling PLACES uses, so `München`, `Muenchen` and `muenchen` are one token."""
    folded = (text or "").lower()
    for bad, good in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        folded = folded.replace(bad, good)
    return re.sub(r"[^a-z0-9]+", "", folded)


def tokens_of(text: str) -> list[str]:
    """The word tokens of a name, keeping internal capitals the board supplied."""
    return [token for token in re.split(r"[^0-9A-Za-zÄÖÜäöüß&]+", text or "") if token]


def strip_place_prefix(company: str) -> str:
    """`Berlin Upvest GmbH` -> `Upvest GmbH`: a leading city token belongs to the
    board, not the employer. A two-token name is left alone, because `Berlin
    Upvest` is as likely the employer's own wording as the board's prefix."""
    parts = tokens_of(company)
    if len(parts) > 2 and fold_place(parts[0]) in PLACES:
        return " ".join(parts[1:])
    return company


def company_from_slug(slug: str) -> str:
    """The employer words after the last city token of a Stepstone slug, or "" when
    the slug names no city: then it carries role words only and cannot name an
    employer, so the row is reported instead of being filed under an invented one
    (`split("-")[-3:]` turned …-DevOps-Engineer-Berlin-Upvest-GmbH into `Berlin
    Upvest GmbH`, gluing the city onto the name)."""
    parts = [part for part in slug.split("-") if part]
    boundary = None
    for index, part in enumerate(parts):
        if fold_place(part) in PLACES:
            boundary = index
    if boundary is None or boundary >= len(parts) - 1:
        return ""
    return " ".join(parts[boundary + 1:])


def bsj_card(raw: str) -> tuple[str, str] | None:
    """One berlinstartupjobs feed title as (role, employer).

    The feed now separates with `//` (`Founding Principal Engineer (m/f/d) //
    Ferto AI`); the lane was written against `Role at Company`. Sweep
    2026-12-05a read twelve items and reported a flat board because only ` at `
    was tried, which is the trap the sweep docstring names: a listing is not a
    posting, and a separator change is not an empty market.
    """
    text = html.unescape(raw or "")
    for pattern in (r"(.+?)\s*//\s*(.+)$", r"(.*?)\s+(?:at|@)\s+(.+)$"):
        found = re.match(pattern, text)
        if found and found.group(1).strip() and found.group(2).strip():
            return clean(found.group(1)), clean(found.group(2))
    return None


def stepstone_company(block: str, url: str = "") -> str:
    """The employer named on one Stepstone card, or "" when the card names none.

    Stepstone nests the name twice over: the logo anchor holds an `<img alt>` and
    the text node wraps its words in `<style>` and `<div>` wrappers, so a pattern
    that wants `alt` on the anchor's own tag matches nothing. Every card then
    fell through to the slug, whose city whitelist knows Berlin but not
    Ravensburg — sweep 2026-12-05a rejected 61 in-lane ads as unnamed while each
    card's logo alt carried the employer verbatim. The logo region stops at the
    company-name node so a neighbouring card's logo cannot answer for this one.
    """
    logo = block.find('data-at="company-logo"')
    if logo >= 0:
        region = block[logo:logo + 6000]
        stop = region.find('data-at="job-item-company-name"')
        if stop > 0:
            region = region[:stop]
        found = re.search(r'alt="([^"]+)"', region)
        if found:
            name = clean(found.group(1))
            if name:
                return name
    found = re.search(r'data-at="job-item-company-name"[^>]*>(.*?)(?=data-at="|$)', block, re.S)
    if found:
        text = re.sub(r"<style[^>]*>.*?</style>", " ", found.group(1), flags=re.S)
        for line in re.sub(r"<[^>]+>", "\n", text).split("\n"):
            name = clean(line)
            if name and "box-sizing" not in name and "{" not in name:
                return name
    slug = re.search(r"stellenangebote--(.+?)--\d+-inline", url or block)
    return company_from_slug(slug.group(1)) if slug else ""


def stepstone_card(block: str) -> dict | None:
    """One Stepstone card: title, url, city, age and the employer.

    The 2026-12 anchor carries `href` *before* `data-at`, so the older pattern
    (`data-at` then `href`) matched nothing on a page holding 25 cards and the
    pass read as markup drift — the same silence a wall produced, which is why
    the fallback below needed this read to be able to tell them apart.
    """
    link = re.search(r'<a[^>]*data-at="job-item-title"[^>]*>(.*?)</a>', block, re.S)
    if not link:
        return None
    tag = link.group(0)[: link.group(0).find(">") + 1]
    href = re.search(r'href="([^"]+)"', tag)
    if not href:
        return None
    url = html.unescape(href.group(1))
    title = clean(link.group(1))
    if not title or "{" in title or "box-sizing" in title:
        return None
    loc = re.search(r'data-at="job-item-location"[^>]*>(.*?)</', block, re.S)
    when = re.search(r'data-at="job-item-timeago"[^>]*>(.*?)</', block, re.S)
    return dict(
        title=title,
        url=url,
        city=clean(re.sub(r"<[^>]+>", " ", loc.group(1))) if loc else "",
        age=clean(re.sub(r"<[^>]+>", " ", when.group(1))) if when else "",
        company=strip_place_prefix(stepstone_company(block, url)),
    )


def jobsch_card(chunk: str) -> dict | None:
    """One jobs.ch vacancy, read from the region its own link opens.

    The board serves each vacancy twice: a preview block, then the link's block
    carrying the title, the place, the workload, the contract type and the
    employer. The preview block ends with the *next* vacancy's link, so a region
    read from `vacancy-serp-item` pairs employer N with the ad of N+1 — sweep
    2026-12-04 filed Bundesverwaltung's BIT ad under Kantonspolizei Zürich and
    RUAG's C5I ad under CONCORDIA that way. A region starts at the link and
    ends at the next one, so everything in it names one vacancy or nothing.
    """
    link = re.search(r'\btitle="([^"]*)"[^>]*\bhref="(/en/vacancies/detail/[^"]*)"', chunk[:800])
    if not link:
        return None
    title = html.unescape(link.group(1)).strip()
    plain = re.sub(r"<[^>]+>", "\n", chunk)
    lines = [html.unescape(line).strip() for line in plain.split("\n") if line.strip()]
    # The body repeats the advertised title. When it does not, this region is
    # another vacancy's, and nothing in it may be filed under this link.
    if title not in lines[:6]:
        return None
    city = ""
    if "Place of work" in lines:
        at = lines.index("Place of work")
        city = next((line for line in lines[at + 1: at + 3] if line != ":"), "")
    company = ""
    employer = re.search(r'c_gray\.700[^"]*fw_bold[^"]*">([^<]*)<', chunk)
    if employer:
        company = html.unescape(employer.group(1)).strip()
    if not company and "Contract type" in lines:
        at = lines.index("Contract type")
        after = [line for line in lines[at + 1: at + 4] if line != ":"]
        if len(after) >= 2:
            company = after[1]
    if company in ("Promoted", "Is this job relevant to you?", "Get alerts for new jobs!"):
        company = ""
    # The region starts mid-tag, so its first "line" is attribute soup; the age
    # is the first head line that parses as a date.
    stamps = [line for line in lines[:6] if recency(line) is not None]
    return dict(
        company=company, title=title, city=city,
        url="https://www.jobs.ch" + html.unescape(link.group(2)),
        age=stamps[0] if stamps else "",
    )


def held_match(company: str, held: set[str]) -> bool:
    """True when the record already holds this employer whatever prefix the board
    glued on: the full name, the brand token alone, or any trailing run of its
    tokens — `plusserver gmbh` inside `Porz plusserver gmbh`.

    Sweep 2026-12-09 reported three employers the record already worked under a
    longer or hyphenated name: `Rapid Data` beside `Rapid Data GmbH
    Unternehmensberatung`, `EMPA` beside `Empa, Materials Science and
    Technology`, and `HUK-COBURG Versicherungsgruppe` beside `HUK-COBURG`. A
    leading run of the board's name is the record's employer, and a name that is
    a whole prefix of a held one is the same employer under a longer legal name,
    so both directions count. The four-character floor keeps a brand token from
    swallowing a longer, genuinely different employer.
    """
    parts = tokens_of(company)
    if not parts:
        return False
    if norm(company) in held or norm(parts[0]) in held:
        return True
    if any(norm(" ".join(parts[index:])) in held for index in range(1, len(parts))):
        return True
    if any(norm(" ".join(parts[:index])) in held for index in range(1, len(parts))):
        return True
    head = norm(company)
    return len(head) >= 4 and any(name.startswith(head) for name in held)


def fetch(url: str, referer: str | None = None, timeout: int = 60) -> bytes:
    headers = {"User-Agent": UA}
    if referer:
        headers["Referer"] = referer
        headers["Accept-Language"] = "de-DE,de;q=0.9"
    req = urllib.request.Request(url, headers=headers)
    return urllib.request.urlopen(req, timeout=timeout).read()


def browser_argv(command: str = BROWSER_CMD) -> list[str]:
    """The argv prefix for the local headless browser, or [] when none is named."""
    return shlex.split(command) if command and command.strip() else []


def browser_fetch(url: str, timeout: int = 120, attempts: int = 2) -> bytes:
    """Fetch one page through the browser, for the walls that only script clears.

    Raises rather than answering empty: a caller that reported an unreadable
    board as read would file nothing and call the market thin. Chromium's own
    error page (ERR_HTTP2_PROTOCOL_ERROR on the first hit, measured 2026-12-12)
    is 42 KB of markup and passed the wall test as a board with no cards, so the
    body is inspected for it here and the request is retried once.
    """
    argv = browser_argv()
    if not argv:
        raise RuntimeError("no browser configured (set JOBSEARCH_BROWSER)")
    # The CLI talks to a daemon that inherits the child's pipes and outlives it,
    # so a captured stdout never reaches EOF and the call sat at the timeout
    # (measured 2026-12-12). Exit code plus a temp file is the whole contract.
    last = ""
    for attempt in range(1, attempts + 1):
        opened = subprocess.run(
            [*argv, "--args", "--no-sandbox", "open", url],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=timeout,
        )
        if opened.returncode != 0:
            last = f"browser open failed (exit {opened.returncode})"
        else:
            time.sleep(BROWSER_SETTLE)
            with tempfile.NamedTemporaryFile(suffix=".html", delete=False) as handle:
                path = handle.name
            try:
                with open(path, "wb") as sink:
                    got = subprocess.run(
                        [*argv, "get", "html", "body"],
                        stdout=sink, stderr=subprocess.DEVNULL, timeout=timeout,
                    )
                with open(path, "rb") as source:
                    body = source.read().decode("utf-8", "replace")
            finally:
                with contextlib.suppress(OSError):
                    os.unlink(path)
            if got.returncode == 0 and body.strip():
                if "ERR_" not in body and "can’t be reached" not in body:
                    return body.encode("utf-8")
                last = "browser could not load the page (Chromium error page)"
            else:
                last = "browser returned no page body"
        if attempt < attempts:
            time.sleep(3)
    raise RuntimeError(last or "browser fetch failed")


def load_xml(raw: bytes) -> ET.Element:
    text = raw.decode("utf-8", "replace")
    for bad, good in (
        ("&nbsp;", "&#160;"), ("&mdash;", "&#8212;"), ("&ndash;", "&#8211;"),
        ("&rsquo;", "&#8217;"), ("&lsquo;", "&#8216;"), ("&ldquo;", "&#8220;"),
        ("&rdquo;", "&#8221;"), ("&hellip;", "&#8230;"), ("&uuml;", "&#252;"),
        ("&auml;", "&#228;"), ("&ouml;", "&#246;"), ("&szlig;", "&#223;"),
    ):
        text = text.replace(bad, good)
    text = re.sub(r"&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)[a-zA-Z]+;", "", text)
    return ET.fromstring(text)


def fix_mojibake(text: str) -> str:
    for bad, good in FEED_MOJIBAKE.items():
        text = text.replace(bad, good)
    return text


def fold_umlauts(text: str) -> str:
    """`für` and `fuer` must fold to one key.

    Dropping the umlaut gives `fr`, which no board ever spells, so a record and
    an advert for the same employer could never match — Bundesamt für Migration
    und Flüchtlinge came back as a new lead on 2026-11-26 for exactly this.
    """
    if not text:
        return ""
    for bad, good in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss"),
                      ("Ä", "Ae"), ("Ö", "Oe"), ("Ü", "Ue")):
        text = text.replace(bad, good)
    return text
def norm(text: str) -> str:
    """Fold a company name to the token a duplicate check compares."""
    text = fix_mojibake(html.unescape(text or "")).lower()
    # `S-Payment GmbH - Ein Unternehmen der DSV-Gruppe` names the parent, not a
    # second employer: sweep 2026-12-05a read it as new while the record held
    # `S-Payment GmbH` from 25v. The clause is cut so both fold to `spayment`;
    # the record's own `S-Management Services GmbH - Ein Unternehmen der
    # DSV-Gruppe` keeps its brand and stays a different employer.
    text = re.split(r"\s*[-–—|]\s*ein unternehmen\b", text)[0]
    text = re.sub(r"\(?\b[mwfdx]{1,2}(?:/[mwdx]{1,2}){1,3}\)?", " ", text)
    text = re.sub(
        r"\b(gmbh|ag|se|sa|mbh|kg|ug|ohg|ev|inc|ltd|llc|group|holding|deutschland"
        r"|germany|gemeinnuetzige|gemeinnützige|co)\b\.?",
        " ",
        text,
    )
    text = fold_umlauts(text)
    return re.sub(r"[^a-z0-9]+", "", text)


def clean(text: str) -> str:
    text = html.unescape(re.sub(r"<[^>]+>", " ", text or ""))
    text = re.sub(r"\((?:m/w/d|w/m/d|m/f/d|all genders|gn|d/m/f|d/f/m|\*)\)", "", text, flags=re.I)
    return re.sub(r"\s+", " ", text).strip(" -–@|*")


def recency(value: str) -> int | None:
    if not value:
        return None
    if re.match(r"^\d{4}-\d\d-\d\d", value):
        # LinkedIn's `<time datetime>` is date-only: without this branch the age
        # is unknown and a two-month-old ad passes every `--max-age` window.
        for fmt, width in (("%Y-%m-%dT%H:%M:%S", 19), ("%Y-%m-%d", 10)):
            try:
                stamp = datetime.strptime(value[:width], fmt).replace(tzinfo=timezone.utc)
                return (datetime.now(timezone.utc) - stamp).days
            except ValueError:
                continue
        return None
    if re.match(r"^(today|heute)\b", value, re.I):
        return 0
    if re.match(r"^(last|this)\s+week", value, re.I):
        return 7
    if re.match(r"^(last|this)\s+month", value, re.I):
        return 30
    if re.match(r"^(gestern|yesterday)\b", value, re.I):
        return 1
    match = re.match(
        r"(?:vor\s+)?(\d+)\s*(minute|minuten|hour|stunde|stunden|tag|tagen|day|days"
        r"|woche|wochen|week|weeks)",
        value,
        re.I,
    )
    if match:
        count, unit = int(match.group(1)), match.group(2).lower()
        if unit.startswith(("minute", "hour", "stunde")):
            return 0
        if unit.startswith(("woche", "week")):
            return count * 7
        return count
    try:
        return (datetime.now(timezone.utc) - parsedate_to_datetime(value)).days
    except (TypeError, ValueError):
        return None


# The parser each board is expected to answer through. A board that yields not
# one in-lane card has drifted markup, not an empty market: Stepstone read 61
# named ads as unnamed on 2026-12-05a and berlinstartupjobs lost its separator
# the same week, both silent until someone read the reject pile.
BOARD_PARSERS = {
    "germantechjobs": "the rss `@`-title match",
    "weworkremotely": "the rss `company: title` split",
    "remoteok": "the api position entries",
    "berlinstartupjobs": "bsj_card",
    "arbeitnow": "the company_name entries",
    "linkedin": "the guest-search card regex",
    "jobsch": "jobsch_card",
    "stepstone": "stepstone_company",
}


def zero_lane_boards(boards: set[str], rows: list[dict], in_lane, unavailable=()) -> list[str]:
    """The requested boards that produced not one in-lane card. Age is not a
    parse question, so the count runs before the recency filter. A board that
    refused is already reported as unavailable and is not called drift."""
    healthy = {r["board"] for r in rows if in_lane(r)}
    refused = set(unavailable)
    return sorted(b for b in boards if b in BOARD_PARSERS and b not in healthy and b not in refused)


# The order the sweep reads them, so the per-board table reads the same way in
# every pass and a board that answered nothing keeps its line.
BOARD_READ_ORDER = (
    "germantechjobs", "stepstone", "berlinstartupjobs", "weworkremotely",
    "remoteok", "arbeitnow", "jobsch", "linkedin",
)


def _board_order(boards) -> list[str]:
    return sorted(
        boards,
        key=lambda b: (BOARD_READ_ORDER.index(b) if b in BOARD_READ_ORDER else len(BOARD_READ_ORDER), b),
    )


def count_by_board(
    boards,
    rows: list[dict],
    fresh: list[dict],
    held_rows: list[dict],
    filed: dict[str, list[dict]],
    unnameable: list[dict],
    in_lane,
) -> dict[str, dict]:
    """One count row per requested board, in read order.

    `lane` runs before the age window on purpose: a board that parsed nothing is
    markup drift, and that question is not about recency. `held` and `new` cover
    only the fresh cards, so a pass that returns nothing new still shows which
    stage emptied it: unread cards, out-of-lane cards, an employer the record
    already holds, or a card whose title was lane material and whose employer
    could not be named (`unnamed`).
    """
    counts = {
        board: dict(read=0, lane=0, fresh=0, held=0, new=0, unnamed=0)
        for board in _board_order(boards)
    }
    for row in rows:
        if row["board"] in counts:
            counts[row["board"]]["read"] += 1
            if in_lane(row):
                counts[row["board"]]["lane"] += 1
    for row in fresh:
        if row["board"] in counts:
            counts[row["board"]]["fresh"] += 1
    for row in held_rows:
        if row["board"] in counts:
            counts[row["board"]]["held"] += 1
    for group in filed.values():
        for row in group:
            if row["board"] in counts:
                counts[row["board"]]["new"] += 1
    for row in unnameable:
        if row["board"] in counts:
            counts[row["board"]]["unnamed"] += 1
    return counts


def board_count_lines(counts: dict[str, dict]) -> list[str]:
    """The per-board table, under a header that names every column."""
    width = max((len(board) for board in counts), default=5)
    width = max(width, len("board"))
    lines = [
        f"  {'board':<{width}} {'read':>6} {'lane':>6} {'fresh':>5} {'held':>5} {'new':>5}"
    ]
    for board, row in counts.items():
        line = (
            f"  {board:<{width}} {row['read']:>6} {row['lane']:>6}"
            f" {row['fresh']:>5} {row['held']:>5} {row['new']:>5}"
        )
        if row["unnamed"]:
            line += f"  unnamed {row['unnamed']}"
        lines.append(line)
    return lines


def wall_reason(page: str) -> str:
    """Why this page is a refusal rather than a board, or "" when it is a board.

    Stepstone answers an anonymous fetch with a 1.8 KB `Challenge Validation`
    page instead of cards (measured 2026-12-09). Parsed as a board that page read
    zero cards, and the alarm blamed markup drift: that sends the next reader
    into `stepstone_company` while the truth is that no markup arrived at all.
    """
    if 'data-at="job-item"' in page:
        return ""
    if "Challenge Validation" in page or 'challenge="ey' in page:
        return "bot wall (Challenge Validation)"
    if len(page) < 4096:
        return f"a {len(page)}-byte page with no job cards"
    return ""


def parse_boards(
    boards: set[str],
    stepstone_searches: list[tuple[str, str]],
    stepstone_depth: int = STEPSTONE_DEPTH,
    jobsch_depth: int = 2,
    linkedin_searches: list[tuple[str, str]] | None = None,
    linkedin_depth: int = 1,
) -> tuple[list[dict], list[dict], dict[str, str]]:
    rows: list[dict] = []
    unnameable: list[dict] = []
    # A board that refused is unfetched, not empty: it is named here instead of
    # being handed to the drift alarm, which would name the wrong cause.
    unavailable: dict[str, str] = {}

    def add(board, company, title, loc, url, date):
        title, company = clean(title), fix_mojibake(clean(company))
        if company and title and "{" not in title and "box-sizing" not in title:
            rows.append(
                dict(board=board, company=company, title=title, loc=clean(loc),
                     url=url or "", date=date or "")
            )
        elif board == "stepstone" and not company and title and "{" not in title:
            unnameable.append(
                dict(company="", title=clean(title)[:80], board=board, url=url or "",
                     reason="employer missing from the card markup and not derivable from the slug")
            )

    if "germantechjobs" in boards:
        root = load_xml(fetch("https://germantechjobs.de/rss", timeout=120))
        for item in root.find("channel").findall("item"):
            match = re.match(r"(.*?)\s*@\s*(.+?)(?:\s*\[([^\]]*)\])?$", item.findtext("title") or "")
            if match:
                add("germantechjobs", match.group(2), match.group(1), "",
                    (item.findtext("link") or "").split("?")[0], item.findtext("pubDate"))
    if "weworkremotely" in boards:
        root = load_xml(fetch("https://weworkremotely.com/categories/remote-devops-sysadmin-jobs.rss"))
        for item in root.find("channel").findall("item"):
            raw = item.findtext("title") or ""
            if ":" in raw:
                company, title = raw.split(":", 1)
                add("weworkremotely", company, title, item.findtext("region"),
                    item.findtext("link"), item.findtext("pubDate"))
    if "remoteok" in boards:
        for entry in json.loads(fetch("https://remoteok.com/api")):
            if "position" in entry:
                add("remoteok", entry.get("company", ""), entry.get("position", ""),
                    entry.get("location", ""), entry.get("url", ""), entry.get("date", ""))
    if "berlinstartupjobs" in boards:
        try:
            # The engineering category, not `/feed/`: the site-wide feed carried
            # account executives and support roles, so the lane filter emptied it
            # and the alarm read that as a broken separator (2026-12-09).
            root = load_xml(fetch("https://berlinstartupjobs.com/engineering/feed/",
                                  referer="https://berlinstartupjobs.com/"))
            for item in root.find("channel").findall("item"):
                card = bsj_card(item.findtext("title") or "")
                if card:
                    add("berlinstartupjobs", card[1], card[0], "Berlin",
                        item.findtext("link"), item.findtext("pubDate"))
        except Exception as exc:  # a board that refuses is unfetched, not empty
            print(f"jobsearch-sweep: bsj unavailable: {exc}", file=sys.stderr)
    if "arbeitnow" in boards:
        # 300 postings a page and the board is ordered by created_at, so page one
        # is not the board: the loop walks pages until one is older than the
        # window it is looking for, and a refusal is named rather than counted.
        for page_number in range(1, 9):
            try:
                payload = json.loads(
                    fetch(f"https://www.arbeitnow.com/api/job-board-api?page={page_number}", timeout=120)
                )
            except Exception as exc:
                print(f"jobsearch-sweep: arbeitnow page {page_number}: {exc}", file=sys.stderr)
                break
            entries = payload.get("data") or []
            if not entries:
                break
            oldest = None
            for entry in entries:
                created = entry.get("created_at")
                stamp = ""
                if isinstance(created, (int, float)):
                    stamp = datetime.fromtimestamp(created, timezone.utc).isoformat()
                    oldest = created if oldest is None else min(oldest, created)
                add("arbeitnow", entry.get("company_name", ""), entry.get("title", ""),
                    entry.get("location", ""), entry.get("url", ""), stamp)
            if oldest and (time.time() - oldest) > 10 * 86400:
                break
            time.sleep(0.4)
    if "linkedin" in boards:
        # The guest search is the one surface the original 25 November rows came
        # from, and it refuses in bursts (429) rather than per query: a refusal
        # is printed and ends that query, never counted as an empty market.
        for query, location in linkedin_searches or []:
            for start in range(0, 25 * linkedin_depth, 25):
                listing = None
                for attempt in range(3):
                    try:
                        listing = fetch(
                            "https://www.linkedin.com/jobs-guest/jobs/api/seeMoreJobPostings/search"
                            f"?keywords={quote(query)}&location={quote(location)}&start={start}"
                        ).decode("utf-8", "replace")
                        break
                    except Exception as exc:
                        print(
                            f"jobsearch-sweep: linkedin {query}/{location} start {start}"
                            f" attempt {attempt + 1}: {exc}",
                            file=sys.stderr,
                        )
                        # A 429 is a burst limit, not a verdict on the query: the
                        # pause grows until the third try, and only then does the
                        # gap get reported.
                        time.sleep(15 * (attempt + 1))
                if listing is None:
                    break
                cards = listing.split("<li>")[1:]
                if not cards:
                    break
                for chunk in cards:
                    chunk = chunk[:12000]
                    href = re.search(r'base-card__full-link[^"]*"[^>]*href="([^"]+)"', chunk)
                    title = re.search(r'base-search-card__title[^>]*>(.*?)</h3>', chunk, re.S)
                    company = re.search(
                        r'base-search-card__subtitle[^>]*>(.*?)</h4>', chunk, re.S
                    )
                    if not (href and title and company):
                        continue
                    loc = re.search(r'job-search-card__location[^>]*>(.*?)</span>', chunk, re.S)
                    when = re.search(r'<time[^>]*datetime="([^"]+)"', chunk)
                    add("linkedin", company.group(1), title.group(1),
                        loc.group(1) if loc else "", href.group(1).split("?")[0],
                        when.group(1) if when else "")
                # The guest API throttles at a couple of requests a second and
                # answers 429 for the rest of that query; a pause between pages
                # is cheaper than losing the market for the pass.
                time.sleep(4)
    if "jobsch" in boards:
        # jobs.ch is the Swiss market, which no German board carries: the card is
        # server-rendered, with the age first, the advertised title on the link,
        # the city under "Place of work" and the employer after the contract
        # type. 22 cards a page, so depth matters here too. The split is on the
        # link, not the preview block: see jobsch_card for the off-by-one.
        for query in ("devops", "sre", "platform", "infrastructure", "kubernetes", "cloud"):
            for depth in range(1, jobsch_depth + 1):
                try:
                    listing = fetch(
                        f"https://www.jobs.ch/en/vacancies/?term={quote(query)}&page={depth}"
                    ).decode("utf-8", "replace")
                except Exception as exc:
                    print(f"jobsearch-sweep: jobs.ch {query} p{depth}: {exc}", file=sys.stderr)
                    break
                cards = listing.split('data-cy="job-link"')[1:]
                if not cards:
                    break
                for chunk in cards:
                    card = jobsch_card(chunk[:24000])
                    if card:
                        add("jobsch", card["company"], card["title"], card["city"],
                            card["url"], card["age"])
                time.sleep(0.5)
    if "stepstone" in boards:
        seen: set[str] = set()
        # Once the browser has answered, the wall is known and the plain fetch is
        # not asked again this pass: it would only pay the refusal every page.
        via_browser = False
        for query, city in stepstone_searches:
            # `&page=` is the board's own paging and each page carries 26 cards,
            # so depth 1 sees a twentieth of a metro search. The city is quoted:
            # `where=Frankfurt am Main` is rejected as a control character and
            # the search was silently skipped until 2026-11-26e.
            for depth in range(1, stepstone_depth + 1):
                url = (
                    f"https://www.stepstone.de/jobs/{query}"
                    f"?radius=30&where={quote(city)}&page={depth}"
                )
                page = ""
                if not via_browser:
                    try:
                        page = fetch(url, referer="https://www.stepstone.de/").decode(
                            "utf-8", "replace"
                        )
                    except Exception as exc:
                        print(
                            f"jobsearch-sweep: stepstone {query}/{city} p{depth}: {exc}",
                            file=sys.stderr,
                        )
                        break
                blocked = wall_reason(page) if page else ""
                if not page or blocked:
                    # The wall is script, so the same URL goes to a real browser
                    # instead of twelve identical refusals that the drift alarm
                    # would later blame on the card markup.
                    try:
                        page = browser_fetch(url).decode("utf-8", "replace")
                        via_browser = True
                    except Exception as exc:
                        unavailable["stepstone"] = (
                            f"{blocked or 'no page'} — browser fallback failed: {exc}"
                        )
                        print(
                            f"jobsearch-sweep: stepstone {query}/{city} p{depth}: "
                            f"{blocked or 'no page'} — browser fallback failed: {exc}",
                            file=sys.stderr,
                        )
                        break
                    blocked = wall_reason(page)
                    if blocked:
                        unavailable["stepstone"] = blocked
                        print(
                            f"jobsearch-sweep: stepstone {query}/{city} p{depth}: {blocked}"
                            f" — a refusal, not an empty market",
                            file=sys.stderr,
                        )
                        break
                    print(
                        f"jobsearch-sweep: stepstone {query}/{city} p{depth}: read through"
                        f" the browser — the plain fetch is walled",
                        file=sys.stderr,
                    )
                cards = page.split('data-at="job-item"')[1:]
                if not cards:
                    break
                fresh_cards = 0
                for block in cards:
                    card = stepstone_card(block[:24000])
                    if not card or card["url"] in seen:
                        continue
                    seen.add(card["url"])
                    fresh_cards += 1
                    add("stepstone", card["company"], card["title"],
                        card["city"], card["url"], card["age"])
                if not fresh_cards:
                    break
                time.sleep(0.8)
            if "stepstone" in unavailable:
                break
        if via_browser:
            # Same daemon, same pipe trap: the close gets an exit code, never a pipe.
            subprocess.run(
                [*browser_argv(), "close"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30,
            )
    return rows, unnameable, unavailable


def gh_activity(company: str) -> dict | None:
    """Best-effort org lookup: a company's public repo cadence, when it has one."""
    tokens = sorted(
        {t for t in re.split(r"[^a-z0-9]+", company.lower()) if len(t) >= 4},
        key=len,
        reverse=True,
    )[:2]
    for slug in dict.fromkeys(tokens + [re.sub(r"[^a-z0-9]+", "", company.lower())]):
        if len(slug) < 4:
            continue
        proc = subprocess.run(["gh", "api", f"/orgs/{slug}"], capture_output=True, text=True)
        if proc.returncode != 0 or not proc.stdout.strip():
            continue
        org = json.loads(proc.stdout)
        if org.get("type") not in ("Organization", "User"):
            continue
        ident = [org.get("login", "").lower().replace("-", ""),
                 (org.get("name") or "").lower().replace(" ", "").replace("-", "")]
        folded = norm(company)
        if not any(i and len(i) >= 4 and i in folded for i in ident):
            continue
        repos = subprocess.run(
            ["gh", "api", f"/orgs/{slug}/repos?sort=pushed&per_page=20"],
            capture_output=True, text=True,
        )
        if repos.returncode != 0:
            return None
        try:
            listing = json.loads(repos.stdout)
        except json.JSONDecodeError:
            return None
        stamps = [r.get("pushed_at") or "" for r in listing if isinstance(r, dict)]
        newest = max(stamps) if stamps else ""
        days = recency(newest) if newest else None
        return dict(slug=slug, last=newest[:10], days=days)
    return None


def self_test() -> int:
    """Offline proof of the two name rules, over the shapes sweep 2026-11-26c
    produced and the slug spellings Stepstone emits. No board is fetched."""
    failures = 0
    total = 0

    def check(label: str, got, want) -> None:
        nonlocal failures, total
        total += 1
        if got != want:
            print(f"FAIL  {label}: got {got!r}, want {want!r}")
            failures += 1
        else:
            print(f"ok    {label}")

    check("city prefix: Berlin Upvest GmbH", strip_place_prefix("Berlin Upvest GmbH"), "Upvest GmbH")
    check("city prefix: Porz plusserver gmbh", strip_place_prefix("Porz plusserver gmbh"), "plusserver gmbh")
    check("city prefix: Lohne Rosenxt Group", strip_place_prefix("Lohne Rosenxt Group"), "Rosenxt Group")
    check("city prefix: Muenchen Acme AG", strip_place_prefix("Muenchen Acme AG"), "Acme AG")
    check("city prefix: München Acme AG folds too", strip_place_prefix("München Acme AG"), "Acme AG")
    check("clean name untouched", strip_place_prefix("Rosenxt Group"), "Rosenxt Group")
    check("two-token name untouched", strip_place_prefix("Berlin Upvest"), "Berlin Upvest")
    check("non-place first token untouched", strip_place_prefix("Zalando SE"), "Zalando SE")
    check("slug: role, city, employer", company_from_slug("DevOps-Engineer-Berlin-Upvest-GmbH"), "Upvest GmbH")
    check("slug: SRE Muenchen", company_from_slug("Senior-SRE-Muenchen-Acme-AG"), "Acme AG")
    check("slug: no city is not a name", company_from_slug("DevOps-Engineer"), "")
    check("slug: city alone is not a name", company_from_slug("Berlin"), "")
    check("parent clause: the board's DSV attribution folds onto the held brand",
          norm("S-Payment GmbH - Ein Unternehmen der DSV-Gruppe"), norm("S-Payment GmbH"))
    check("parent clause: a sibling under the same parent stays distinct",
          norm("S-Management Services GmbH - Ein Unternehmen der DSV-Gruppe") == norm("S-Payment GmbH"), False)
    check("bsj: the current `//` separator names role and employer",
          bsj_card("Founding Principal Engineer (m/f/d) // Ferto AI"),
          ("Founding Principal Engineer", "Ferto AI"))
    check("bsj: the older `at` separator still reads",
          bsj_card("DevOps Engineer at Acme GmbH"), ("DevOps Engineer", "Acme GmbH"))
    check("bsj: a digest title naming no employer is not a card",
          bsj_card("Berlin Startup Jobs weekly digest"), None)
    # The 2026-12-05a card markup: the logo alt moved onto an <img> inside the
    # anchor, and the name node wraps its words in <style> + <div>. Both read.
    card_markup = (
        '<a data-at="company-logo" data-genesis-element="COMPANY_LOGO_LINK" href="https://www.stepstone.de/cmp/de/x-123/jobs">'
        '<style>.res-1m{box-sizing:border-box;margin:0;}</style>'
        '<img class="res-1m" alt="Vetter Pharma-Fertigung GmbH &amp; Co. KG" src="data:image/gif;base64,AA"/></a>'
        '<span data-at="job-item-company-name"><style>.res-215{box-sizing:border-box;}</style>'
        '<span><div>Vetter Pharma-Fertigung GmbH &amp; Co. KG</div></span></span>'
        '<span data-at="job-item-location">Ravensburg</span>'
    )
    check("stepstone: the logo img alt names the employer",
          stepstone_company(card_markup), "Vetter Pharma-Fertigung GmbH & Co. KG")
    check("stepstone: without the alt the name node still names it",
          stepstone_company(card_markup.replace('alt="Vetter Pharma-Fertigung GmbH &amp; Co. KG"', 'alt=""')),
          "Vetter Pharma-Fertigung GmbH & Co. KG")
    # The slug fallback keeps its rule: a city outside the whitelist names no
    # employer, so the card must answer from its own markup instead.
    check("stepstone: a small-town slug alone names nobody",
          stepstone_company('<div><span data-at="job-item-company-name"></span></div>',
                            "https://www.stepstone.de/stellenangebote--DevOps-Engineer-Ravensburg-Vetter-Pharma-Fertigung-GmbH-Co-KG--14764161-inline.html"),
          "")
    check("stepstone: the same slug names it when the city is known",
          stepstone_company("",
                            "https://www.stepstone.de/stellenangebote--DevOps-Engineer-Berlin-Upvest-GmbH--14845346-inline.html"),
          "Upvest GmbH")
    # A jobs.ch region opens at the vacancy's own link, whose block repeats the
    # title and carries the employer: the pair can be filed. A region that
    # repeats another title is a shifted one and files nothing, which is the
    # off-by-one that put the BIT ad under Kantonspolizei on 2026-12-04.
    jobsch = (
        'id="vacancy-link-c80c796b" tabindex="0" title="DevOps Engineer C5I" '
        'href="/en/vacancies/detail/c80c796b/" data-discover="true">'
        '<div>2 days ago</div><div>DevOps Engineer C5I</div>'
        '<span>Place of work</span><span>:</span><p>Thun</p>'
        '<span>Contract type</span><span>:</span><p>Permanent position</p>'
        '<p class="textStyle_caption1 c_gray.700 fw_bold">RUAG AG</p>'
    )
    card = jobsch_card(jobsch) or {}
    check("jobs.ch: the employer beside its own ad", card.get("company"), "RUAG AG")
    check("jobs.ch: the link's own url", card.get("url"),
          "https://www.jobs.ch/en/vacancies/detail/c80c796b/")
    check("jobs.ch: the place under Place of work", card.get("city"), "Thun")
    check("jobs.ch: the age from the head", card.get("age"), "2 days ago")
    check("jobs.ch: a region repeating another title files nothing",
          jobsch_card(jobsch.replace('<div>DevOps Engineer C5I</div>', '<div>Other Role</div>')), None)
    check("jobs.ch: a preview block has no vacancy link",
          jobsch_card('<div data-cy="serp-item-x"><div>Other Role</div><p class="c_gray.700 fw_bold">ACME AG</p>'), None)
    check("jobs.ch: without the bold node the contract-type line names it",
          (jobsch_card(jobsch.replace('<p class="textStyle_caption1 c_gray.700 fw_bold">RUAG AG</p>', '<p>RUAG AG</p>')) or {}).get("company"),
          "RUAG AG")
    check("jobs.ch: an employer the region does not name stays unnamed",
          (jobsch_card(jobsch.replace('<p class="textStyle_caption1 c_gray.700 fw_bold">RUAG AG</p>', '')) or {}).get("company"),
          "")
    held = {norm("Upvest GmbH"), norm("plusserver gmbh"), norm("Rosenxt Group")}
    check("held: city-prefixed name matches", held_match(strip_place_prefix("Berlin Upvest GmbH"), held), True)
    check("held: prefixed name matches by suffix", held_match("Porz plusserver gmbh", held), True)
    check("held: brand token alone matches", held_match("plusserver", held), True)
    check("held: a new employer does not", held_match("Zalando SE", held), False)
    # 2026-12-09: three employers on the record reappeared under a longer or
    # hyphenated name and would have been filed a second time.
    check("held: Rapid Data is held under its legal name",
          held_match("Rapid Data", {norm("Rapid Data GmbH Unternehmensberatung")}), True)
    check("held: EMPA is held under the institute's full name",
          held_match("EMPA", {norm("Empa, Materials Science and Technology")}), True)
    check("held: HUK-COBURG Versicherungsgruppe is held as HUK-COBURG",
          held_match("HUK-COBURG Versicherungsgruppe", {norm("HUK-COBURG")}), True)
    check("key: prefixed and clean names fold alike", norm(strip_place_prefix("Berlin Upvest GmbH")), norm("Upvest GmbH"))
    check(
        "key: the three sweep 2026-11-26c duplicates fold onto their held rows",
        [norm(strip_place_prefix(n)) for n in ("Berlin Upvest GmbH", "Porz plusserver gmbh", "Lohne Rosenxt Group")],
        [norm(n) for n in ("Upvest GmbH", "plusserver gmbh", "Rosenxt Group")],
    )
    # 2026-12-04 filed `Albedis` beside the held `Albedis SA`: the Swiss suffix
    # was not in the alternation above, so the two names folded to different keys.
    check("legal suffix: Albedis SA folds onto Albedis", norm("Albedis SA"), norm("Albedis"))
    check("held: a braced name matches its suffixed row", held_match("Albedis", {norm("Albedis SA")}), True)
    check("legal suffix: sa is not a prefix of SAS", norm("SAS Institute"), "sasinstitute")
    check("umlauts: Kältemaschinen folds onto Kaeltemaschinen",
          norm("Kältemaschinen"), norm("Kaeltemaschinen"))
    check("umlauts: für and fuer agree", norm("für"), norm("fuer"))
    check("age: a date-only stamp parses (LinkedIn emits this)", recency("2026-11-19") is not None, True)
    check("age: last week counts as seven days", recency("Last week"), 7)
    lane_probe = lambda r: "devops" in r["title"].lower()
    check("alarm: a zero-row board is named, a healthy one is not",
          zero_lane_boards({"stepstone", "jobsch"},
                           [dict(board="stepstone", title="Accountant"),
                            dict(board="jobsch", title="DevOps Engineer")],
                           lane_probe),
          ["stepstone"])
    check("alarm: a board with an in-lane card reads healthy",
          zero_lane_boards({"stepstone"}, [dict(board="stepstone", title="DevOps Engineer")], lane_probe),
          [])
    # 2026-12-09: Stepstone served a 1.8 KB Challenge Validation page, the sweep
    # parsed zero cards, and the alarm blamed `stepstone_company`. A wall is not
    # drift and must not send the next reader into the parser.
    check("wall: the Challenge Validation page is a refusal, not a board",
          wall_reason('<html><head><title>Challenge Validation</title></head></html>'),
          "bot wall (Challenge Validation)")
    check("wall: a page carrying job cards is a board",
          wall_reason('<div data-at="job-item">x</div>'), "")
    check("wall: a tiny card-free page is named by its size",
          wall_reason("<html>nope</html>"), "a 17-byte page with no job cards")
    check("alarm: a refused board is unavailable, not drift",
          zero_lane_boards({"stepstone"}, [], lane_probe, {"stepstone": "bot wall (Challenge Validation)"}),
          [])
    # The per-board table is the fix for the quiet failure: one total per stage
    # let a board that parsed nothing look like a flat market, so each stage is
    # counted per board and printed with its header.
    count_rows = [
        dict(board="stepstone", title="DevOps Engineer"),
        dict(board="stepstone", title="Accountant"),
        dict(board="jobsch", title="Platform Engineer"),
    ]
    counts = count_by_board(
        {"jobsch", "stepstone"}, count_rows,
        fresh=[count_rows[0], count_rows[2]],
        held_rows=[count_rows[0]],
        filed={norm("Acme AG"): [count_rows[2]]},
        unnameable=[dict(board="stepstone", title="SRE (m/f/d)")],
        in_lane=lambda r: "engineer" in r["title"].lower(),
    )
    check("counts: the table follows read order, not the set's",
          list(counts), ["stepstone", "jobsch"])
    check("counts: stepstone read two, one in lane, one held, one unnamed",
          counts["stepstone"],
          dict(read=2, lane=1, fresh=1, held=1, new=0, unnamed=1))
    check("counts: jobsch's single fresh card became a candidate",
          counts["jobsch"], dict(read=1, lane=1, fresh=1, held=0, new=1, unnamed=0))
    check("counts: a board nobody requested has no line",
          list(count_by_board({"stepstone"}, [], [], [], {}, [], lane_probe)), ["stepstone"])
    table = board_count_lines(counts)
    check("counts: the header names every column",
          table[0].split(), ["board", "read", "lane", "fresh", "held", "new"])
    check("counts: an unnamed card is called out on its board's line",
          [line for line in table if line.startswith("  stepstone")],
          ["  stepstone      2      1     1     1     0  unnamed 1"])
    # 2026-12-12: the current card puts href before data-at, which the older
    # pattern read as an empty page. The card parser is checked on that order.
    live_card = (
        '<a class="res-xaz43y" data-genesis-element="ANCHOR" '
        'href="https://www.stepstone.de/stellenangebote--Platform-Engineer-Leipzig-caplog-x-GmbH--14833615-inline.html" '
        'data-testid="job-item-title" data-at="job-item-title"><div><div>Platform Engineer (m/w/d)</div></div></a>'
        '<a data-at="company-logo"><img alt="caplog-x GmbH" src="data:image/gif;base64,AA"/></a>'
        '<span data-at="job-item-company-name"><span><div>caplog-x GmbH</div></span></span>'
        '<span data-at="job-item-location">Leipzig</span>'
        '<span data-at="job-item-timeago">Vor 2 Tagen</span>'
    )
    card = stepstone_card(live_card) or {}
    check("stepstone: href before data-at still names the ad", card.get("title"),
          "Platform Engineer")
    check("stepstone: the card's own url", card.get("url"),
          "https://www.stepstone.de/stellenangebote--Platform-Engineer-Leipzig-caplog-x-GmbH--14833615-inline.html")
    check("stepstone: the employer beside the title", card.get("company"), "caplog-x GmbH")
    check("stepstone: city and age ride along", (card.get("city"), card.get("age")),
          ("Leipzig", "Vor 2 Tagen"))
    check("stepstone: a block without a title link is not a card",
          stepstone_card('<div><span data-at="job-item-location">Leipzig</span></div>'), None)
    # The browser fallback: the prefix is split, not assumed to be one token,
    # and an empty setting is a refusal to use a browser at all.
    check("browser: a bare command is one token", browser_argv("agent-browser"), ["agent-browser"])
    check("browser: a nix shell prefix keeps its arguments",
          browser_argv("nix shell -c agent-browser"),
          ["nix", "shell", "-c", "agent-browser"])
    check("browser: an empty setting turns the fallback off", browser_argv(""), [])
    check("browser: whitespace is not a command", browser_argv("   "), [])
    check("stepstone: depth two is the default", STEPSTONE_DEPTH, 2)
    check("stepstone: Hamburg and Koeln ride the default cities",
          all(city in STEPSTONE_CITIES.split(",") for city in ("Hamburg", "Koeln")), True)
    print(f"{total - failures}/{total} passed")
    return 1 if failures else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--held", help="file of employer names the record already holds (needed unless --self-test)")
    ap.add_argument("--self-test", action="store_true", help="prove the name rules offline and exit")
    ap.add_argument("--out", help="write the ranked JSON here instead of stdout")
    ap.add_argument("--max-age", type=int, default=7, help="days a posting may be old")
    ap.add_argument("--limit", type=int, default=25, help="employers to report")
    ap.add_argument("--boards", default="germantechjobs,weworkremotely,remoteok,berlinstartupjobs,stepstone,arbeitnow,jobsch")
    ap.add_argument("--stepstone-queries", default=STEPSTONE_QUERIES)
    ap.add_argument("--stepstone-cities", default=STEPSTONE_CITIES)
    ap.add_argument("--stepstone-depth", type=int, default=STEPSTONE_DEPTH, help="pages per query/city (26 cards each)")
    ap.add_argument("--jobsch-depth", type=int, default=2, help="pages per jobs.ch query (22 cards each)")
    ap.add_argument("--linkedin-queries", default="devops,sre,platform engineer,infrastructure engineer")
    ap.add_argument("--linkedin-locations", default="Germany,Switzerland,Austria,Netherlands")
    ap.add_argument("--linkedin-depth", type=int, default=1, help="pages per query/location (25 cards each)")
    ap.add_argument("--gh", action="store_true", help="attribute GitHub activity (bounded gh api calls)")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    if not args.held:
        ap.error("--held is required outside --self-test")

    boards = {b.strip() for b in args.boards.split(",") if b.strip()}
    pages = [
        (q.strip(), c.strip())
        for q in args.stepstone_queries.split(",")
        for c in args.stepstone_cities.split(",")
    ] if "stepstone" in boards else []

    linkedin_searches = [
        (q.strip(), l.strip())
        for q in args.linkedin_queries.split(",")
        for l in args.linkedin_locations.split(",")
    ] if "linkedin" in boards else []
    rows, unnameable, unavailable = parse_boards(
        boards, pages, args.stepstone_depth, args.jobsch_depth,
        linkedin_searches, args.linkedin_depth,
    )
    held = {norm(line.strip()) for line in open(args.held, encoding="utf-8") if line.strip()}

    def in_lane(row: dict) -> bool:
        if not LANE.search(row["title"]) or OUT.search(row["title"]):
            return False
        if row["loc"] and BAD_LOC.search(row["loc"]) and not GOOD_LOC.search(row["loc"]):
            return False
        if row["board"] in ("remoteok", "weworkremotely") and row["loc"] and not GOOD_LOC.search(row["loc"]):
            return False
        return True

    fresh = [
        row for row in rows
        if in_lane(row) and (recency(row["date"]) is None or recency(row["date"]) <= args.max_age)
    ]

    candidates: dict[str, list[dict]] = {}
    rejected: list[dict] = list(unnameable)
    held_rows: list[dict] = []
    for row in fresh:
        company = row["company"]
        if held_match(company, held):
            held_rows.append(row)
            continue
        if not company or len(company) < 4 or TRUNCATED.search(company):
            rejected.append(dict(company=company, title=row["title"], board=row["board"],
                                 url=row["url"], reason="unverifiable name (truncated by card markup)"))
            continue
        if AGENCY.search(company):
            rejected.append(dict(company=company, title=row["title"], board=row["board"],
                                 url=row["url"], reason="agency or consultancy"))
            continue
        folded = norm(strip_place_prefix(company))
        candidates.setdefault(folded, []).append(row)

    ranked = []
    for rows_for in candidates.values():
        rows_for.sort(key=lambda r: recency(r["date"]) if recency(r["date"]) is not None else 999)
        ages = [recency(r["date"]) for r in rows_for if recency(r["date"]) is not None]
        activity = gh_activity(rows_for[0]["company"]) if args.gh else None
        gh_weight = 0
        if activity and activity["days"] is not None:
            gh_weight = 3 if activity["days"] <= 30 else 2 if activity["days"] <= 90 else 1 if activity["days"] <= 365 else 0
        newest = min(ages) if ages else None
        # A lead without an advert URL cannot be applied to, so it is ranked
        # below every lead that carries one: the lane files actionable rows.
        link = any(row["url"] for row in rows_for)
        ranked.append(
            dict(
                company=rows_for[0]["company"],
                postings=rows_for,
                fresh=newest,
                gh=activity,
                agency=bool(AGENCY.search(rows_for[0]["company"])),
                has_link=link,
                score=round(len(rows_for) * 2 + gh_weight * 2, 1),
            )
        )
    ranked.sort(key=lambda o: (not o["has_link"], -o["score"], -len(o["postings"]), o["company"]))

    by_board = count_by_board(boards, rows, fresh, held_rows, candidates, unnameable, in_lane)
    payload = dict(
        parsed=len(rows),
        fresh_in_lane=len(fresh),
        held=len(held),
        new=sum(len(v) for v in candidates.values()),
        linked=sum(1 for o in ranked if o["has_link"]),
        boards=dict(Counter(r["board"] for v in candidates.values() for r in v)),
        by_board=by_board,
        unavailable=unavailable,
        ranked=ranked[: args.limit],
        rejected=rejected[:40],
    )
    text = json.dumps(payload, indent=1, ensure_ascii=False)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            fh.write(text + "\n")
        print(
            f"jobsearch-sweep: parsed {payload['parsed']} | fresh {payload['fresh_in_lane']}"
            f" | new {payload['new']} | rejected {len(rejected)} -> {args.out}"
        )
    else:
        print(text)
    print("jobsearch-sweep: per board, cards read then the pass's stages")
    print("\n".join(board_count_lines(by_board)))
    for board, why in sorted(unavailable.items()):
        print(f"jobsearch-sweep: {board} unavailable — {why}", file=sys.stderr)
    zero = zero_lane_boards(boards, rows, in_lane, unavailable)
    for board in zero:
        print(
            f"jobsearch-sweep: ALARM — {board} parsed zero in-lane cards;"
            f" the expected parser is {BOARD_PARSERS[board]}: the markup"
            f" drifted, this is not an empty market",
            file=sys.stderr,
        )
    return 1 if zero else 0


if __name__ == "__main__":
    sys.exit(main())
