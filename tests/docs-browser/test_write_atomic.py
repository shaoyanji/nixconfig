#!/usr/bin/env python3
"""Fixture for lib/docs-browser/build.py's output write.

The browser's output directory can be read-only while the two generated files
inside it stay writable. In that shape a sibling temp file can never be created,
so write_atomic may fall back to an in-place write only for an existing writable
target; a missing or read-only target must still refuse.
"""

from __future__ import annotations

import importlib.util
import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "docs_browser_build", ROOT / "lib" / "docs-browser" / "build.py"
)
build = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build)


class WriteAtomicTest(unittest.TestCase):
    def test_writable_directory_still_uses_the_atomic_path(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            target = Path(tmpdir) / "manifest.json"
            target.write_text("old", encoding="utf-8")

            build.write_atomic(target, "new")

            self.assertEqual(target.read_text(encoding="utf-8"), "new")
            self.assertEqual(list(Path(tmpdir).glob(".manifest.json.tmp-*")), [])

    @unittest.skipIf(os.geteuid() == 0, "root can create files in a 0555 directory")
    def test_readonly_directory_falls_back_for_a_writable_target(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            out = Path(tmpdir)
            target = out / "manifest.json"
            target.write_text("old", encoding="utf-8")
            target.chmod(0o666)
            out.chmod(0o555)
            try:
                build.write_atomic(target, "new")
                self.assertEqual(target.read_text(encoding="utf-8"), "new")
            finally:
                out.chmod(0o755)

    @unittest.skipIf(os.geteuid() == 0, "root can create files in a 0555 directory")
    def test_readonly_directory_refuses_a_missing_target(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            out = Path(tmpdir)
            out.chmod(0o555)
            try:
                with self.assertRaises(PermissionError):
                    build.write_atomic(out / "manifest.json", "new")
            finally:
                out.chmod(0o755)

    @unittest.skipIf(os.geteuid() == 0, "root can write a 0444 file")
    def test_readonly_directory_refuses_a_readonly_target(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            out = Path(tmpdir)
            target = out / "manifest.json"
            target.write_text("old", encoding="utf-8")
            target.chmod(0o444)
            out.chmod(0o555)
            try:
                with self.assertRaises(PermissionError):
                    build.write_atomic(target, "new")
                self.assertEqual(target.read_text(encoding="utf-8"), "old")
            finally:
                out.chmod(0o755)


if __name__ == "__main__":
    unittest.main()
