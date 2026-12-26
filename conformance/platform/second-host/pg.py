#!/usr/bin/env python3
"""Isolated database lifecycle for the synthetic support host."""

from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PLATFORM_DIR = HERE.parent
if str(PLATFORM_DIR) not in sys.path:
    sys.path.insert(0, str(PLATFORM_DIR))

from _pg_runner import run_pg_suite  # noqa: E402

CASES = {
    "testRuntimeAndDelivery": "support.runtime-delivery",
    "testCurrentGuard": "support.current-guard",
    "testDeliveryLostAck": "support.delivery-lost-ack",
    "testOwnerRevokedBeforeWrite": "support.owner-revoke",
    "testSourceHashConflict": "support.source-conflict",
    "testInvalidContextProvider": "support.invalid-context-provider",
    "testIndependentConfirmedAction": "support.direct-confirmed-action",
}

if __name__ == "__main__":
    sys.exit(run_pg_suite(HERE / "phpunit.xml", "second-host", CASES))
