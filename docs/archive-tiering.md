# Archive tiering — a measured no

Decision measured on 2026-12-10 against the live `email_archive` database on
delphi (PostgreSQL 19.0, aarch64). The question: do cold rows leave Postgres for
Iceberg/parquet in object storage, queried through DuckDB, while hot rows stay?
The answer is no, and the measurements are the note.

## The split, measured

Per-table sizes (`pg_total_relation_size` et al., not estimates):

| component | size | share of table |
| :--- | ---: | ---: |
| `emails` total | 148 MB over 14,642 rows | — |
| heap | 15 MB | 10% |
| **indexes** | **69 MB** | **47%** |
| — of which `emails_search_idx` (FTS) | 60 MB | 41% |
| — six other indexes | 9 MB | 6% |
| TOAST (the bodies) | 64 MB | 43% |

The rest of the database is noise: `email_triage` 7.7 MB, everything else under
5 MB each, database total 183 MB.

The 3.6x overhead-over-text ratio is real but mis-attributed if read as "row
storage is expensive". Decomposed: `body_plain` sums to **41 MB** (avg 2,864
bytes). The bodies cost 64 MB as TOAST — a 1.6x, mostly compression-failure
overhead on short texts. The larger half of the overhead is the index side, and
one index — the full-text search index — is 40% of the entire table cost. That
index is not waste; it is the product's core feature.

**Bloat: none measured.** `n_dead_tup` on `emails` is 0 — the table is vacuumed
clean. `pgstattuple` is not installed, so the honest statement is limited to
dead-tuple statistics: there is no bloat problem to measure.

## Cold rows: how many actually exist

The cold hypothesis fails at the first measurement:

- Rows carrying `TRASH` or `SPAM` labels: **zero**. The archive deletes nothing
  and junks nothing; there is no cold-by-status population at all.
- Rows older than one year: 6,512 (44%), holding **17 MB** of body text.
- Rows older than two years: 3,783 (26%).
- Rows newer than 30 days: 3,522 (24%).

Cold-by-age rows are also *smaller* than hot rows: the pre-2025 mail averages
~2.6 KB of body against ~2.8 KB for recent mail — the archive is job-search
heavy now, and older rows are mostly small personal mail. Tiering at a one-year
cutoff moves at most ~44% of everything, in practice less: proportional upper
bound **~65 MB** out of 148 MB.

## Growth, measured

| month | rows in | body bytes |
| :--- | ---: | ---: |
| 2026-06 | 161 | 568 kB |
| 2026-09 | 689 | 1.3 MB |
| 2026-10 | 924 | 2.6 MB |
| 2026-11 | 2,363 | 6.1 MB |
| 2026-12 (first 10 days) | 1,519 | 3.0 MB |

Current rate is application-season mail: ~2,000 rows/month. At the measured
all-in cost of 10.4 KB per row (heap + indexes + toast), the table grows
**~20 MB/month, ~240 MB/year** — and this rate is a peak, not a trend; the
application season ends.

## The tiering that already happened

2,831 rows carry `attachment_path` — the binary payload of the archive already
lives on the filesystem, not in Postgres. The expensive part of the archive was
tiered out by design before this question was asked. What remains in Postgres is
the part databases are for.

## Threshold and verdict

A cold tier pays for itself when the cold payload is large enough that keeping
it hot costs something measurable: backup windows, cache pressure, vacuum time,
disk cost. On a self-hosted host with the database on NVMe, nothing hurts at
183 MB and nothing would hurt at 2 GB — Postgres serves multi-GB tables from
RAM without noticing. A generous trigger point is **~10 GB of cold payload**;
the honest one is tens of GB.

Time to that threshold at the measured growth rate: the whole database adds
240 MB/year, so 10 GB total arrives in roughly **40 years**. Even if the
application-season rate somehow became permanent and doubled, two decades.
Against that, the saving on offer today is ~65 MB — 0.003% of the pool device —
purchased with object storage, parquet, DuckDB, a second query path in
mail-atlas, a search index that cannot span the boundary, and a backup story
that splits in two.

**Verdict: measured no.** Not "no for now, revisit quarterly" — the numbers do
not approach the threshold on any planning horizon. If the `emails` table ever
does become a storage concern, the first lever is the full-text index
configuration (41% of table cost), not row eviction; and the first measurement
should be whether anything hurts, not how big the table is.

## What this turn did not do

No migration, no schema change, no dropped or rewritten tables. The archive is
as it was; this note is the deliverable.
