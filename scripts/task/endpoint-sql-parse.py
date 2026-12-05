#!/usr/bin/env python3
"""endpoint-sql-parse.py — every archive route and schema parses, offline.

The failure this catches: NpgsqlRest type-checks these files at startup and
exits, so a route naming a column the schema does not have takes the whole API
down on the activation that ships it. Reading a `.sql` file proves nothing —
`body_plain` and `body_txt` look equally right in a diff — so the files are
parsed by PostgreSQL itself in a throwaway cluster.

Parse-only means nothing is executed: `PREPARE` compiles a statement (syntax,
names, types, casts) and stops before running it, so no row is read or written
and no data is needed. The schema is applied first because a name only resolves
against tables that exist — a schema that cannot apply is the same defect one
step earlier — and `pg_trgm` is created because `dbInit` creates it.

Discovery is by content, not by a directory list: a file opening with the `HTTP`
annotation is a route and is compiled, any other `.sql` is a schema and is
applied. A plugin that adds a directory is covered without editing this script,
which is the point — a route outside the gate ships unparsed.

One psql process compiles every route: each statement sits in a `DO` block whose
exception handler turns the server's message into a notice, so one broken file
neither aborts the pass nor costs a process (62 startups measured 7 s of spawns
on the netbook, against 0.15 s for the single script).

Exit: 0 every file parses, 1 a file does not, 2 cannot tell (no PostgreSQL, or
nothing found, which is a broken discovery rather than a clean tree).
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROUTE_HEADER = re.compile(r"-- HTTP [A-Z]+")
# A bind parameter, but never the second colon of a cast: `:confidence::real`
# carries one parameter and one cast, and `::real` is not a name.
PARAM = re.compile(r"(?<!:):([a-z_][a-z0-9_]*)")
NOTICE = re.compile(r"NOTICE:  parse-(ok|fail) (\d+) ::(.*)")


def repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def fail_line(message: str) -> None:
    lines = message.splitlines() or [""]
    print(f"FAIL {lines[0]}", file=sys.stderr)
    for line in lines[1:]:
        print(f"       {line}", file=sys.stderr)


def run(cmd: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, **kwargs)


def main() -> int:
    root = Path(os.environ.get("ENDPOINT_SQL_ROOT") or repo_root())

    missing = [c for c in ("psql", "initdb", "pg_ctl") if not shutil.which(c)]
    if missing:
        print(
            f"endpoint-sql: {', '.join(missing)} required — this gate needs a "
            "PostgreSQL to parse with",
            file=sys.stderr,
        )
        return 2

    routes: list[tuple[Path, str]] = []
    schemas: list[Path] = []
    for path in sorted((root / "modules").rglob("*.sql")):
        if "node_modules" in path.parts:
            continue
        lines = path.read_text(errors="replace").splitlines()
        if lines and ROUTE_HEADER.fullmatch(lines[0].strip()):
            text = "\n".join(l for l in lines if not l.lstrip().startswith("--"))
            routes.append((path.relative_to(root), text.strip()))
        else:
            schemas.append(path)

    if not routes or not schemas:
        print(
            f"endpoint-sql: found {len(routes)} route(s) and {len(schemas)} "
            f"schema(s) under {root}/modules — a tree with neither is not a pass",
            file=sys.stderr,
        )
        return 2

    work = Path(tempfile.mkdtemp())
    data = work / "data"
    server = [str(Path(shutil.which("psql")).parent / "psql")]

    def psql(*args: str, db: str = "parse") -> subprocess.CompletedProcess:
        return run([*server, "-X", "-q", "-h", str(work), "-U", "postgres",
                    "-d", db, *args])

    def stop() -> None:
        run([shutil.which("pg_ctl"), "-D", str(data), "-m", "immediate", "stop"])
        shutil.rmtree(work, ignore_errors=True)

    try:
        # Socket-only: `listen_addresses=''` makes the port decoration, so this
        # cannot collide with the host's own 5432, and fsync is off because the
        # cluster is deleted before the next command.
        started = run([
            shutil.which("initdb"), "-D", str(data), "-U", "postgres",
            "-A", "trust", "--no-sync", "-E", "UTF8",
        ])
        if started.returncode != 0:
            print("endpoint-sql: initdb failed", file=sys.stderr)
            print(started.stderr.strip()[:600], file=sys.stderr)
            return 2
        started = run([
            shutil.which("pg_ctl"), "-D", str(data), "-l", str(work / "server.log"),
            "-w", "-o",
            f"-k {work} -c listen_addresses='' -c fsync=off -c synchronous_commit=off",
            "start",
        ])
        if started.returncode != 0:
            print("endpoint-sql: the throwaway server did not start", file=sys.stderr)
            print((work / "server.log").read_text()[:800], file=sys.stderr)
            return 2

        if psql("-c", "create database parse", db="postgres").returncode != 0:
            print("endpoint-sql: cannot create the scratch database", file=sys.stderr)
            return 2
        psql("-c", "create extension if not exists pg_trgm")

        # A plugin schema may name a table another schema creates, so a failed
        # pass is retried after the rest instead of reported at once: `rglob`
        # order is not a dependency graph, and inventing one here would be a
        # second source of truth. A set that stops making progress is the failure.
        failed = 0
        applied = 0
        pending = list(schemas)
        errors: dict[Path, str] = {}
        for _ in range(3):
            if not pending:
                break
            again = []
            for schema in pending:
                result = psql("-v", "ON_ERROR_STOP=1", "-f", str(schema))
                if result.returncode == 0:
                    applied += 1
                else:
                    again.append(schema)
                    errors[schema] = error_of(result.stderr)
            if len(again) == len(pending):
                break
            pending = again
        for schema in pending:
            fail_line(f"{schema.relative_to(root)}\nthe schema does not apply: "
                      f"{errors.get(schema, 'unknown error')}")
            failed += 1
        if not pending:
            print(f"ok   {applied} schema file(s) apply")

        bodies = []
        script = work / "parse.sql"
        with script.open("w") as out:
            for index, (path, text) in enumerate(routes):
                if not text:
                    bodies.append("!the file holds no statement")
                    continue
                if text.count(";") > 1:
                    # psql runs `prepare …; select 2` as two commands, so the tail
                    # never entered the plan — the one shape that executed instead
                    # of being judged. No file in the tree carries two, so a count
                    # is enough; splitting on `;` inside a string literal is what
                    # a parser would add and this does not need.
                    bodies.append("!more than one statement — NpgsqlRest publishes "
                                  "one route per file")
                    continue
                # `null` for every bind parameter: psql does not interpolate
                # inside a quoted string, so the value is substituted here. A
                # parameter is never read, so its content cannot decide the
                # verdict, and the cast a statement carries still applies.
                statement = PARAM.sub("null", text)
                bodies.append(statement)
                out.write(
                    f"do $ep$ begin execute $rt$prepare r{index} as "
                    f"{statement}$rt$; "
                    f"raise notice $n$parse-ok {index} ::$n$; "
                    f"exception when others then "
                    f"raise notice $n$parse-fail {index} :: %$n$, sqlerrm; "
                    f"end $ep$;\n"
                )

        verdicts: dict[int, tuple[str, str]] = {}
        if bodies.count("!") < len(bodies):
            result = psql("-A", "-t", "-f", str(script))
            for status, index, detail in NOTICE.findall(result.stderr):
                verdicts[int(index)] = (status, detail.strip())

        for index, (path, _) in enumerate(routes):
            body = bodies[index]
            if body.startswith("!"):
                fail_line(f"{path}\n{body[1:]}")
                failed += 1
                continue
            status, detail = verdicts.get(index, ("", ""))
            if status == "fail":
                fail_line(f"{path}\n{detail}")
                failed += 1
            elif status != "ok":
                fail_line(f"{path}\nno verdict from the parser")
                failed += 1

        if failed:
            print("FAIL: a route or schema does not parse — NpgsqlRest exits on "
                  "this at startup.", file=sys.stderr)
            return 1
        print(f"PASS: {len(routes)} route(s) compile against {applied} schema "
              f"file(s); nothing was executed.")
        return 0
    finally:
        stop()


def error_of(stderr: str) -> str:
    for line in stderr.splitlines():
        if "ERROR:" in line:
            return line.split("ERROR:", 1)[1].strip()
    return stderr.strip().splitlines()[0] if stderr.strip() else "unknown error"


if __name__ == "__main__":
    sys.exit(main())
