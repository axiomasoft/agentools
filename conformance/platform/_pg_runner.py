"""Shared isolated PostgreSQL test runner loader for conformance/platform suites."""

from __future__ import annotations

import importlib.util
from pathlib import Path
from typing import Mapping

REPO_ROOT = Path(__file__).resolve().parents[2]
PG_RUNNER_PATH = REPO_ROOT / "packages/agentools-postgres/tests/run.py"


def run_pg_suite(phpunit_xml: Path, suite_name: str, cases: Mapping[str, str]) -> int:
    spec = importlib.util.spec_from_file_location("agentools_pg_lifecycle", PG_RUNNER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Cannot load PostgreSQL test runner: {PG_RUNNER_PATH}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return int(module.main(phpunit_xml, suite_name, dict(cases)))
