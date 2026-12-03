"""Tests for tools/validate_hardening_manifests.py."""

from __future__ import annotations

import json
import sys
import unittest
from dataclasses import replace
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import validate_hardening_manifests as validator  # noqa: E402


def _case(spec: validator.ManifestSpec, scenario: str, index: int) -> dict[str, object]:
    return {
        "id": f"{spec.id_prefix}{index:03d}",
        "scenario": scenario,
        "phase": sorted(spec.phases)[0],
        "category": sorted(spec.categories)[0],
        "result": "deny",
        "retryable": False,
        "trust_seam": "seam",
        "applicability": ["php", "dart"],
        "semantic_code": "ok",
    }


class ValidateHardeningManifestsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.spec = replace(
            validator.SPECS[0],
            path="manifest.json",
            required_scenarios=frozenset({"a", "b"}),
            required_consumers=(),
            contract_terms=(),
            minimum_source_markers=0,
            refusal_codes=frozenset(),
        )

    def _run(self, cases: list[dict[str, object]], schema: str | None = None) -> list[str]:
        with TemporaryDirectory() as directory:
            root = Path(directory)
            contracts = root / "verification/root/contracts"
            contracts.mkdir(parents=True)
            (contracts / "manifest.md").write_text("", encoding="utf-8")
            document = {"schema_version": schema or self.spec.schema_version, "cases": cases}
            (root / "manifest.json").write_text(json.dumps(document), encoding="utf-8")
            _, errors = validator.manifest_errors(self.spec, root, frozenset())
            return errors

    def test_repository_manifests_are_green(self) -> None:
        _, errors = validator.validate()
        self.assertEqual(errors, [])

    def test_complete_manifest_is_green(self) -> None:
        self.assertEqual(self._run([_case(self.spec, "a", 1), _case(self.spec, "b", 2)]), [])

    def test_missing_required_scenario_is_reported(self) -> None:
        errors = self._run([_case(self.spec, "a", 1)])
        self.assertTrue(any("missing required scenarios" in error for error in errors))

    def test_duplicate_ids_are_reported(self) -> None:
        errors = self._run([_case(self.spec, "a", 1), _case(self.spec, "b", 1)])
        self.assertTrue(any("unique" in error for error in errors))

    def test_retryable_case_is_rejected_when_manifest_forbids_it(self) -> None:
        retryable = _case(self.spec, "a", 1) | {"retryable": True}
        errors = self._run([retryable, _case(self.spec, "b", 2)])
        self.assertTrue(any("retryable must be false" in error for error in errors))

    def test_wrong_schema_version_is_reported(self) -> None:
        errors = self._run([_case(self.spec, "a", 1)], schema="other/v1")
        self.assertEqual(len(errors), 1)

    def test_unlisted_refusal_code_is_reported(self) -> None:
        case = _case(self.spec, "a", 1) | {"semantic_code": "undocumented"}
        errors = self._run([case, _case(self.spec, "b", 2)])
        self.assertIn("confirmation_security: contract missing undocumented", errors)

    def test_wrong_json_types_are_reported(self) -> None:
        case = _case(self.spec, "a", 1)
        for key in ("id", "scenario", "phase", "category", "result", "semantic_code"):
            with self.subTest(key=key):
                self.assertTrue(self._run([case | {key: []}, _case(self.spec, "b", 2)]))

    def test_missing_consumer_is_reported(self) -> None:
        spec = replace(self.spec, required_scenarios=frozenset(), required_consumers=("Nope.php",))
        with TemporaryDirectory() as directory:
            root = Path(directory)
            contracts = root / "verification/root/contracts"
            contracts.mkdir(parents=True)
            (contracts / "manifest.md").write_text("", encoding="utf-8")
            document = {"schema_version": spec.schema_version, "cases": [_case(spec, "a", 1)]}
            (root / "manifest.json").write_text(json.dumps(document), encoding="utf-8")
            _, errors = validator.manifest_errors(spec, root, frozenset({"Other.php"}))
        self.assertEqual(errors, ["confirmation_security: missing consumer Nope.php"])


if __name__ == "__main__":
    unittest.main()
