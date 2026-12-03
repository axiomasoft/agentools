#!/usr/bin/env python3
"""Regression tests for revision-scoped coverage carriers."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from tools import spec_lint


class CoverageCarrierTests(unittest.TestCase):
    def test_coverage_write_targets_v1(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            revision = root / "spec" / "v1"
            current_fixtures = root / "fixtures" / "v1"
            other = root / "fixtures" / "other"
            revision.mkdir(parents=True)
            current_fixtures.mkdir(parents=True)
            other.mkdir(parents=True)
            untouched = other / "coverage.md"
            untouched.write_text("untouched\n", encoding="utf-8")

            errors: list[str] = []
            spec_lint.apply_coverage_mode(
                revision,
                rules=[],
                coverage={},
                errors=errors,
                write=True,
                check=False,
            )

            self.assertEqual([], errors)
            self.assertEqual("untouched\n", untouched.read_text(encoding="utf-8"))
            rendered = (current_fixtures / "coverage.md").read_text(encoding="utf-8")
            self.assertIn("revision `v1`", rendered)
            self.assertIn("spec/v1 --coverage --write", rendered)


if __name__ == "__main__":
    unittest.main()
