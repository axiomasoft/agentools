#!/usr/bin/env python3
"""Actual isolated PostgreSQL lifecycle for local host journey cases."""

from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PLATFORM_DIR = HERE.parent
if str(PLATFORM_DIR) not in sys.path:
    sys.path.insert(0, str(PLATFORM_DIR))

from _pg_runner import run_pg_suite  # noqa: E402

CASES = {
    "testHostJourneyAndDuplicate": "host-e2e.host-duplicate",
    "testHostRevocation": "host-e2e.host-revoke",
    "testHostRevocationBeforeModelIo": "host-e2e.host-revoke-preflight",
    "testSupportJourneyAndHashConflict": "host-e2e.support-conflict",
    "testLostDeliveryReceipt": "host-e2e.lost-receipt",
    "testDeliveryOutageBeforeDispatch": "host-e2e.delivery-outage",
}

if __name__ == "__main__":
    sys.exit(run_pg_suite(HERE / "phpunit.xml", "host-e2e", CASES))
