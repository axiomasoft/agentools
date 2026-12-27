#!/usr/bin/env python3
"""Run the real isolated PostgreSQL backup/restore rehearsal."""

from __future__ import annotations

import sys
from pathlib import Path

PLATFORM_DIR = Path(__file__).resolve().parents[1]
if str(PLATFORM_DIR) not in sys.path:
    sys.path.insert(0, str(PLATFORM_DIR))

from _pg_runner import REPO_ROOT, run_pg_suite  # noqa: E402

CASES = {"testCleanInstallBackupRestoreAndProjectionRebuild": "bootstrap.restore-projection-usage"}

if __name__ == "__main__":
    sys.exit(
        run_pg_suite(
            REPO_ROOT / "packages/agentools-postgres/tests/Recovery/phpunit.xml",
            "bootstrap-restore",
            CASES,
        )
    )
