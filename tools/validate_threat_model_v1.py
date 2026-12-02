#!/usr/bin/env python3
"""Scriptable checks for threat-model-v1.md (P1.2 validation helper)."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "verification/root/contracts/threat-model-v1.md"

OWNER_PHASES = {"P2", "P3", "P4", "P5", "P6", "P7", "P8", "P9", "P10"}


def main() -> int:
    text = CONTRACT.read_text(encoding="utf-8")
    ids = re.findall(r"^\| TM-(\d{3}) \|", text, flags=re.MULTILINE)
    mappings = re.findall(r"^\| (TM-\d{3}) \| (F\d{2}) [^|]+\|", text, re.MULTILINE)
    expected = {(f"TM-{i:03d}", f"F{i:02d}") for i in range(1, 15)}
    if len(ids) != len(expected) or set(mappings) != expected:
        print("incomplete or duplicate threat/finding mapping", file=sys.stderr)
        return 1
    guarantees = (CONTRACT.parent / "hardening-guarantees-v1.md").read_text()
    inventory = (CONTRACT.parent / "migration-inventory-v1.md").read_text()
    claims = [line for line in guarantees.splitlines() if line.startswith(("| G-", "| NG-"))]
    for threat_id, finding_id in mappings:
        if not any(threat_id in claim for claim in claims):
            print(f"no guarantee or explicit non-guarantee for {threat_id}", file=sys.stderr)
            return 1
        if finding_id != "F14" and f"{finding_id} / {threat_id}" not in inventory:
            print(f"missing migration for {finding_id}", file=sys.stderr)
            return 1
    if "| mitigated |" in text.lower():
        print("forbidden mitigated rows without evidence", file=sys.stderr)
        return 1
    for phase in OWNER_PHASES:
        if phase not in text:
            print(f"missing owner phase reference: {phase}", file=sys.stderr)
            return 1
    if "partially trusted" not in text.lower() or "untrusted" not in text.lower():
        print("missing trust classes", file=sys.stderr)
        return 1
    if "exactly-once" not in text or "secure" not in text:
        print("missing scoped secure/exactly-once language", file=sys.stderr)
        return 1
    print(f"threat-model v1 checks ok ({len(set(ids))} TM ids)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
