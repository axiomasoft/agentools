"""Every validator the hardening evidence runs must exist and pass."""

from __future__ import annotations

import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import hardening_evidence  # noqa: E402


class HardeningEvidenceValidatorTests(unittest.TestCase):
    def test_every_declared_validator_runs_green(self) -> None:
        for phase, checks in hardening_evidence.CHECKS.items():
            for check in checks:
                with self.subTest(phase=phase, check=check):
                    command = hardening_evidence.validator_command(check)
                    result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, check=False)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_manifest_validators_are_known_to_the_checker(self) -> None:
        from tools import validate_hardening_manifests

        known = {spec.name for spec in validate_hardening_manifests.SPECS}
        self.assertEqual(hardening_evidence.MANIFEST_VALIDATORS, known)


if __name__ == "__main__":
    unittest.main()
