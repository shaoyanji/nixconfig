---
name: vera-job-round
description: "100-job Vera-offloaded search and appflow deduplication round, paired with application packet prep and Postgres-first mail atlas triage."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['vera', 'apps', 'job-application', 'email', 'jev', 'workflow']
    related_skills: ['vera', 'apps', 'jobsearch-pipeline', 'job-scout-lane', 'jev-mail-routing']
---

# vera-job-round — Vera browser sweep + appflow + mail atlas

Run a bounded 100-job discovery, deduplication, application-packet, and mail-triage
round without putting Chromium load on `delphi` (2 vCPU) or `lumi` (961 MiB).

## Host split and SSH tunnel

- **Vera (4 vCPU, 8 GiB):** all browser rendering (`agent-browser`, `firecrawl-local`
  on `127.0.0.1:3002`, and `lt-screen`). Reach from `delphi` via `lumi` (`devji@100.110.93.14`
  -> `vera-elven-goddess.lt.internal`), preferring `scripts/task/vera-lane.sh`.
- **Delphi (2 vCPU):** Postgres `email_archive` / `applications` (`127.0.0.1:8080`),
  TypeSafe `jev-latest` triage, and Nix/Typst packet builds (`appflow-packet.sh`).

## 1. Triage mail atlas (`email_archive`) first

1. Run `task apps:queue:resolve` and check `curl -fsS http://127.0.0.1:8080/api/queue-health`.
2. Resolve stale (>365d) `action|human` rows and self-sent outbound rows in `review|human`.
3. Route remaining `review|human` and `action|human` items through TypeSafe `jev-latest`
   (`https://api.typesafe.ai/v1/systemone`, `type: "choice"`, threshold `p >= 0.80`,
   margin `>= 0.15`) after checking sent mail.
4. **API trap:** `POST /api/triage-resolve` takes `{"messageId": "..."}` only; passing
   `classifier` makes NpgsqlRest return `404`. `POST /api/triage-upsert` accepts
   `messageId`, `classifier`, `tier`, `owner`, `reason`, `confidence`.

## 2. Search and dedupe 100 unique jobs on Vera

1. Export the held oracle once: `FORMAT=json LIM=5000 bash scripts/task/apps-db.sh list`.
   Fold legal suffixes (`GmbH`, `AG`, `SE`, `Inc`, etc.), umlauts, and city words so
   tracked employers are never re-filed.
2. **Board scraping choice:**
   - Use `task vera:page -- <ats-url>...` (`agent-browser`) for direct Greenhouse,
     Ashby, Lever, Personio, and Recruitee boards.
   - `job-page-scrape.py` (`vera:page`) only matches ATS URL shapes and returns `count=0`
     on multi-company boards (`germantechjobs.de`, `swissdevjobs.ch`, `devitjobs.*`,
     `berlinstartupjobs.com`). For those, pipe a Python worker to Vera calling
     `http://127.0.0.1:3002/v2/scrape` (`formats: ["rawHtml", "markdown"]`,
     `max_workers=4..6`) to pull `ItemList` JSON-LD links, then per-job `JobPosting`
     JSON-LD (`hiringOrganization.name`, `title`, `jobLocation`) + JD markdown.
   - For interactive/visible browser checks on Vera, use `lt-screen start`,
     `lt-screen browser <url>`, `lt-screen status`, `lt-screen stop` (`~2 GiB` RAM,
     15 min idle timeout). Avoid `task vera:browser -- eval "..."` with parens; pipe
     scripts over `stdin` (`bash -s` / `python3 -`) to avoid double-SSH quote loss.

## 3. File 50 + 50 into `appflow` and build packets

1. **Two hard `apps-scout.sh` / `apps-db.sh` traps:**
   - `--sweep` must match `YYYY-MM-DD[a-z]` (single lowercase letter, e.g. `2026-12-01v`).
   - `apps-db.sh` enforces a **50-writes-per-10-minute** ceiling across `add`, `upsert`,
     and `update`. File a 100-job round as **50 + 50** separated by a 10-minute window.
2. Save captured JD markdown (`>= 40` non-empty lines) to `~/.config/appflow/jd/<id>.txt`.
3. During the 10-minute write cooldown, run the application workflow on top new leads:
   - `task agents:apps:select ID=<id> FORMAT=text`
   - Write grounded `~/.config/appflow/letter-<slug>.json` (every claim backed by repo/CV;
     explicitly state stack gaps).
   - `EMAIL_ARCHIVE_API=http://127.0.0.1:8080 bash scripts/task/appflow-packet.sh --id <id> --letter <file> --language de`
   - Once the cooldown clears, run `task apps:update -- <id> --expect-stage lead --status "packet built ..."` and verify `task apps:status`.

Truth: `scripts/task/vera-lane.sh`, `scripts/task/vera-scout.py`,
`scripts/task/apps-scout.sh`, `scripts/task/apps-db.sh`, `scripts/task/appflow-packet.sh`.
