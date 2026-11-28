---
name: jev-mail-routing
description: "Postgres-first email routing with sent-mail context and one Jev decision; never IMAP mutation or outbound mail."
version: 0.1.0
author: Shaoyan Ji (shaoyanji), Hermes Agent
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: ['email', 'jev', 'triage', 'postgres']
    related_skills: ['mail-archive', 'jevdecide']
---

# jev-mail-routing — Postgres first, Jev second

Use this when unresolved archive mail needs routing without burning tokens or
re-walking IMAP. The archive already knows the inbox, the sent folder and the
application pipeline; IMAP is the importer's problem, not the router's.

## The order

1. **Read Postgres.** `task agents:mail:jev-route` asks
   `/api/jev-candidates` for unresolved `review`/`action`/ownerless mail,
   bounded by `LIM`, `DAYS` and `OWNER`.
2. **Check thread context before any model.** `/api/thread-context` takes
   `sender`, `subject` and `threadId`, returns matching `sent` rows and the
   `applications` rows linked through `application_mail` in one query. A sent
   reply newer than the inbound message is an automatic close candidate; no
   model call is spent on it.
3. **Ask Jev once.** The remaining messages go to TypeSafe Jev as one choice:
   `reply_needed`, `appflow_update`, `auto_resolve` or `needs_human`, gated at
   probability 0.8 and margin 0.15. `jev-decide` is preferred when present;
   the direct TypeSafe `/v1/systemone` lane reads `TYPESAFE_API_KEY` from
   `~/.hermes/.env`. A transport failure is a refusal, not a guessed label.
4. **Default is dry-run.** The task emits TOON. `APPLY=1` writes only
   `triage-upsert` or `triage-resolve` through the archive API. It never
   mutates IMAP and never sends outbound mail.

## Commands

```bash
task agents:mail:jev-route LIM=25 DAYS=14                 # dry run, TOON
task agents:mail:jev-route OWNER=human APPLY=1            # write archive verdicts
task checks:mail:jev-route:test                           # offline proof
```

`FORMAT=json` is the machine boundary; default TOON is what an agent reads.
`EMAIL_ARCHIVE_API` may name either the service root or its `/api` prefix.

## Operational truths

- The sent importer is `email-archive-import-sent.service` on delphi. It reads
  `[Gmail]/Sent Mail` and labels rows `sent`; the inbox importer stays
  `email-archive-import.service` and labels rows `inbox`.
- CamelCase parameters are the API contract: `threadId`, not `thread_id`.
- A 200 with `[]` means no sent/application context, not a broken query.
- Do not broaden `auto_resolve` to application linkage alone: a linked
  application proves relevance, not that the person replied.
- The router's classifier name is `jev-mail-router-v1`; changing what a verdict
  means means bumping that name.

Truth: `scripts/task/email-jev-route.py`,
`modules/services/email-archive-endpoints/thread-context.sql`,
`modules/services/email-archive-endpoints/jev-candidates.sql`.
