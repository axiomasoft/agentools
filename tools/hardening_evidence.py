#!/usr/bin/env python3
"""Capture current contract checks and named PHP/Dart tests for release acceptance."""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
from tools.storage_chaos import preflight_dsn

REPORT = "verification/findings/hardening-execution.json"
CHECKS = {
    "P1": ("threat_model_v1", "hardening_guarantees_v1", "resource_envelope_v1"),
    "P2": ("confirmation_security", "confirmation_boundary"),
    "P3": ("token_replay",),
    "P4": ("idempotency_lease",),
    "P5": ("event_store",),
}
# Validators that are cases of tools/validate_hardening_manifests.py.
MANIFEST_VALIDATORS = frozenset({"confirmation_security", "token_replay", "idempotency_lease", "event_store"})


def validator_command(check: str) -> list[str]:
    if check in MANIFEST_VALIDATORS:
        return [sys.executable, "-E", "tools/validate_hardening_manifests.py", "--only", check]
    return [sys.executable, "-E", f"tools/validate_{check}.py"]
# Each required file must contribute at least one passing, non-skipped test.
SUITES = {
    "P2": (("ConfirmationServiceTest", "ConfirmationSecurityModelTest", "GatePolicyTest",
            "SliceConfirmationGatesTest", "DurableReplayGateTest", "PlatformBindingTest", "ConfirmationProtocolTest"),
           ("confirmation_service", "confirmation_security_model", "gate_policy", "durable_replay_gate", "platform_binding", "confirmation_protocol")),
    "P3": (("TokenEnvelopeTest", "ConfirmationTokenStoreTest", "PdoPostgresConfirmationTokenStoreTest",
            "DurableReplayGateTest"), ("token_envelope", "confirmation_token_store", "durable_replay_gate")),
    "P4": (("LeaseFenceTest", "FencingGateTest", "IdempotencyCoordinatorTest", "PdoPostgresIdempotencyStoreTest"),
           ("lease_fence", "fencing_gate", "idempotency_coordinator", "sql_idempotency_store")),
    "P5": (("EventStoreGateTest", "EventStoreCollisionTest", "PdoPostgresEventStoreTest",
            "InMemoryEventStoreTest", "JournalAppenderStoreTest", "AuditRedactionTest"),
           ("event_store_gate", "event_store_collision", "in_memory_event_store", "journal_appender_store",
            "audit_redaction", "sql_event_store")),
}

# A suite containing unrelated passing tests does not establish these guarantees.
REQUIRED_CASES = {
    "PlatformBindingTest": {"testSharedPlatformBindingsDenySubstitutionAndForgedProof"},
    "platform_binding": {"dart.confirmation.expired", "dart.confirmation.tenant", "dart.confirmation.replay"},
    "TokenEnvelopeTest": {"testManifestParseAndVerifyCases"},
    "token_envelope": {"manifest parse and verify cases"},
    "PdoPostgresConfirmationTokenStoreTest": {"testRestartDeniesPreviouslyPresentedToken"},
    "durable_replay_gate": {"new protocol instance shares store and denies replay"},
    "FencingGateTest": {"testPostgresTakeoverDoesNotLetStaleWorkerComplete"},
    "lease_fence": {"takeover fences stale complete fail and heartbeat"},
    "PdoPostgresEventStoreTest": {"testAtomicTwoEventBatchRollback", "testPagesAbutWithoutGaps"},
    "event_store_collision": {"atomic two-event batch rolls back on conflict", "payload collision"},
    "sql_event_store": {"keyset load uses seq greater than after and limit plus one"},
}

# Generated reports can legitimately change during the run. Only versioned gate inputs
# and new source files affect the identity of the code being exercised.
INPUTS = ("tools", "php", "dart", "fixtures", "verification/root", "benchmarks", "spec",
          "scripts", "packages/agentools-core", "conformance/src", "conformance/bin", "conformance/adapters")


def source_commit() -> str:
    status = subprocess.check_output(
        ["git", "status", "--porcelain", "--untracked-files=normal", "--", *INPUTS], cwd=ROOT, text=True)
    if status.strip():
        raise ValueError(f"uncommitted verification inputs: {status.splitlines()[:3]}")
    return subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()


def checksum(value: dict[str, Any]) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def php_suites(path: Path) -> dict[str, list[str]]:
    suites: dict[str, list[str]] = {}
    for case in ET.parse(path).iter("testcase"):
        if len(case) or not case.get("file"):
            raise ValueError(f"incomplete PHP test: {case.get('name')}")
        suite = Path(case.attrib["file"]).stem
        suites.setdefault(suite, []).append(case.attrib["name"])
    return suites


def dart_suites(output: str) -> dict[str, list[str]]:
    suite_names: dict[int, str] = {}
    tests: dict[int, tuple[int, str]] = {}
    suites: dict[str, list[str]] = {}
    finished = False
    for line in output.splitlines():
        event = json.loads(line)
        if event["type"] == "suite":
            suite = event["suite"]
            suite_names[suite["id"]] = Path(suite["path"]).stem.removesuffix("_test")
        elif event["type"] == "testStart":
            case = event["test"]
            tests[case["id"]] = (case["suiteID"], case["name"])
        elif event["type"] == "testDone":
            if event["result"] != "success" or event["skipped"]:
                raise ValueError(f"incomplete Dart test: {tests[event['testID']][1]}")
            if not event["hidden"]:
                suite_id, name = tests[event["testID"]]
                suites.setdefault(suite_names[suite_id], []).append(name)
        elif event["type"] == "done":
            finished = event["success"] is True
    if not finished:
        raise ValueError("incomplete Dart test run")
    return suites


def checked_phases(doc: dict[str, Any], commit: str) -> set[str]:
    if not isinstance(doc, dict):
        return set()
    body = dict(doc)
    if (body.pop("sha256", None) != checksum(body) or body.get("schema") != "hardening-execution/v1"
            or body.get("source_commit") != commit):
        return set()
    checked = set()
    for phase, checks in CHECKS.items():
        phase_data = body.get("phases", {}).get(phase, {})
        if phase_data.get("validators") != list(checks):
            continue
        required = SUITES.get(phase, ((), ()))
        for language, names in zip(("php", "dart"), required):
            results = phase_data.get(language, {})
            if set(results) != set(names) or not all(
                isinstance(tests, list) and tests and all(isinstance(t, str) and t for t in tests)
                and REQUIRED_CASES.get(name, set()).issubset(tests)
                for name, tests in results.items()
            ):
                break
        else:
            checked.add(phase)
    return checked


def current_phases() -> set[str]:
    try:
        return checked_phases(json.loads((ROOT / REPORT).read_text()), source_commit())
    except (OSError, ValueError, TypeError, AttributeError):
        return set()


def capture() -> None:
    report = ROOT / REPORT
    report.parent.mkdir(parents=True, exist_ok=True)
    report.unlink(missing_ok=True)
    commit = source_commit()
    preflight_dsn(os.environ.get("AGENTOOLS_TEST_PG_DSN"), connect=True)
    phases: dict[str, dict[str, Any]] = {}
    for phase, checks in CHECKS.items():
        for check in checks:
            subprocess.run(validator_command(check), cwd=ROOT, check=True)
        phases[phase] = {"validators": list(checks)}
    with tempfile.TemporaryDirectory() as tmp:
        xml = Path(tmp) / "phpunit.xml"
        subprocess.run(["php", "vendor/bin/phpunit", "--fail-on-skipped", "--fail-on-risky",
                        "--fail-on-empty-test-suite", "--log-junit", str(xml)], cwd=ROOT / "php",
                       env={**os.environ, "AGENTOOLS_TEST_PG_REQUIRED": "1"}, check=True)
        php = php_suites(xml)
    dart = dart_suites(subprocess.check_output(
        ["dart", "test", "--reporter=json"], cwd=ROOT / "dart/agentools", text=True))
    for phase, (php_names, dart_names) in SUITES.items():
        phases[phase]["php"] = {name: sorted(php[name]) for name in php_names}
        phases[phase]["dart"] = {name: sorted(dart[name]) for name in dart_names}
    doc = {"schema": "hardening-execution/v1", "source_commit": commit, "phases": phases}
    doc["sha256"] = checksum(doc)
    if checked_phases(doc, source_commit()) != set(CHECKS):
        raise ValueError("incomplete or stale hardening evidence")
    with tempfile.NamedTemporaryFile(mode="w", dir=report.parent, delete=False) as handle:
        json.dump(doc, handle, sort_keys=True, indent=2)
        handle.write("\n")
    Path(handle.name).replace(report)
    print(f"{REPORT} covers {', '.join(phases)} at {commit}")


if __name__ == "__main__":
    capture()
