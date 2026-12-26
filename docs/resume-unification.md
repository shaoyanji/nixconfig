# Unified resume: one source, one template, many outputs

## Why

Measured 2026-12-26 on delphi:

- Canonical English JSON Resume `~/.config/appflow/resume.json`: 10 projects, 2 education entries.
- Public projection `lib/matt/resume.json`: the same facts with the contact block stripped.
- Gist `b7b844737e6469c9160bf41aa8970068` (`resume.json`, feeds resume-mcp on lumi): 18 projects, 3 education entries.
- German corpus `lib/matt/lebenslauf.json`: 10 projects, 2 education entries.
- Gist `541b117a49173c4ba8c23b5d126b1fd1` (`lebenslauf.json`, feeds resume-mcp): 18 projects, 3 education entries.
- `lib/matt/cv.typ` and `resume-mcp/cv.typ` are byte-identical today.
- `ryoku-cv` is a static HTML page with two PDFs that do not read the canonical source (phase 2, out of scope here).

The MCP therefore hands out a different resume than the site PDFs and the job packet built from the canonical file. `task matt:gist:drift` guards canonical to projection to corpus coverage; it does not check the two gists or `cv.typ` parity.

## Canonical chain

1. English facts: `~/.config/appflow/resume.json` (JSON Resume v1.0.0, private contact block).
2. Public projection: `lib/matt/resume.json` (contact stripped), read by the site and the gates.
3. German corpus: `lib/matt/lebenslauf.json`, a translation of the same roles and projects; `matt:gist:drift` checks it.
4. Template: `lib/matt/cv.typ`, mirrored byte-for-byte to `resume-mcp/cv.typ`.
5. Outputs:
   - Six site PDFs built by `lib/matt-site.nix` (`cvPdf`, `--pdf-standard ua-1`, `SOURCE_DATE_EPOCH=1`, typeset + ATS gates).
   - On-demand PDFs from `resume-mcp` (gist to `cv.typ`).
   - Job packets from `agents:apps:packet` (canonical to `cv.typ`).

## Phase 1 — build this

`scripts/task/resume-unify.sh`, one read-only gate and one planner built on `bash`, `jq`, `python3` and `gh`:

- `check` (default): report each leg as `ok` or `DRIFT` with the differing keys and counts, exit 1 on any drift:
  1. canonical to projection (`work`, `projects`, `education`, `skills`, `languages` equal after contact strip)
  2. canonical to English gist `b7b844737e6469c9160bf41aa8970068`
  3. German corpus to German gist `541b117a49173c4ba8c23b5d126b1fd1`
  4. `lib/matt/cv.typ` to `resume-mcp/cv.typ` by sha256 (fetch `raw.githubusercontent.com/shaoyanji/resume-mcp/main/cv.typ` when no local override)
  5. call `bash scripts/task/matt-gist.sh drift` for coverage; do not duplicate it
- `plan`: print the `gh api -X PATCH /gists/<id>` payloads that would bring both gists into parity, without writing.
- `apply` (only when `APPLY=1`): execute the plan. Do not run `apply` in this lane; publishing gists is an operator call.
- Env overrides for fixture runs without network: `CANONICAL`, `VENDORED`, `LEBENSLAUF`, `CV_TYP`, `MCP_CV_TYP`, `RESUME_GIST`, `LEBENSLAUF_GIST`, `CACHE_DIR`. A `file:` prefix on a gist or `MCP_CV_TYP` value reads a local fixture; otherwise use `gh gist view <id> --raw` or curl.

Wire the gate and its test:

- career:unify:check in `taskfiles/career.yml` runs `bash scripts/task/resume-unify.sh check`.
- career:unify:plan in `taskfiles/career.yml` runs `bash scripts/task/resume-unify.sh plan`.
- checks:resume-unify:test in `taskfiles/checks.yml`, listed as `leaf` in `flake/check-inventory.nix` and added to `checks:quick` deps.
- Fixture `tests/resume-unify/run.sh` with seeded canonical, projection, gist and `cv.typ` copies proving: ok on parity, exit 1 on an extra gist project, exit 1 on `cv.typ` mismatch, `plan` emits valid JSON for both gist filenames and strips contact fields from the projection.

## Constraints

- Follow `AGENTS.md`: log an xs claim before editing, never run `nix flake check` on delphi, never build or compile on delphi or lumi, never touch `modules/secrets`, format Nix edits with `alejandra`, never `git add -A` or `commit -a`, commit only named paths with `git commit --only -- <paths>`, push over HTTPS with `gh auth git-credential`.
- Do not run `apply`, do not write the live gists, do not edit `lib/matt/*.json` facts and do not edit `docs/resume-unification.md`; facts are the operator's.
- Do not resurrect the older Go/pdfcpu line-breaking project (`resume-pdf-linebreaking-uax14-knuthplass`). The template is Typst `cv.typ`, shared byte-for-byte; a second renderer splits the resume again.
- Gates to run and quote verbatim in the report: task career:unify:check, task checks:resume-unify:test, `task checks:tests:orphaned`, `task checks:tasks`, `task checks:prose`.
- Report shape: files changed, each gate's output and exit code, commit sha, push state, xs `done` row on this subject.
