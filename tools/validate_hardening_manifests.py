#!/usr/bin/env python3
"""Validate the hardening case manifests under fixtures/hardening/.

Each manifest lists adversarial cases shared by the PHP and Dart SDKs. The
check is structural: every case has the closed field set, ids are unique, the
required scenarios and refusal codes are covered, and the source files that
consume the manifests still exist.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
SKIPPED_DIRECTORIES = frozenset({".git", "vendor", "node_modules", ".dart_tool"})
RESULTS = frozenset({"allow", "deny"})


@dataclass(frozen=True)
class ManifestSpec:
    name: str
    path: str
    schema_version: str
    id_prefix: str
    phases: frozenset[str]
    categories: frozenset[str]
    retryable_must_be_false: bool
    required_scenarios: frozenset[str]
    required_consumers: tuple[str, ...]
    refusal_codes: frozenset[str]


SPECS: tuple[ManifestSpec, ...] = (
    ManifestSpec(
        name="confirmation_security",
        path="fixtures/hardening/confirmation-security-v1.json",
        schema_version="confirmation-security-cases/v1",
        id_prefix="CNF-SAFE-",
        phases=frozenset(("prepare", "commit")),
        categories=frozenset(("success", "validation", "precondition", "permission")),
        retryable_must_be_false=True,
        required_scenarios=frozenset(
            (
                "approval_wrong_args",
                "approval_wrong_descriptor",
                "approval_wrong_policy",
                "approval_wrong_proposal",
                "approval_wrong_version",
                "authorization_revoked",
                "caller_actor_injection_absent",
                "caller_approval_injection_absent",
                "caller_authorizer_injection_absent",
                "caller_clock_injection_absent",
                "caller_descriptor_injection_absent",
                "caller_dual_control_override_absent",
                "caller_policy_injection_absent",
                "cross_tenant_resource",
                "duplicate_approver",
                "expired_approval",
                "insufficient_quorum",
                "null_proposer",
                "policy_changed",
                "policy_downgraded",
                "policy_missing",
                "redacted_denial",
                "revoked_approval",
                "same_proposer",
            )
        ),
        required_consumers=(
            "SliceToolCoordinator.php",
            "SliceToolCoordinatorFactory.php",
            "DayEndOrchestrator.php",
            "ConfirmationProtocolTest.php",
            "confirmation_protocol_test.dart",
            "ConfirmationService.php",
            "confirmation_service.dart",
            "PSR-4",
            "agentools.dart",
        ),
        refusal_codes=frozenset(()),
    ),
    ManifestSpec(
        name="token_replay",
        path="fixtures/hardening/token-replay-v1.json",
        schema_version="token-replay-cases/v1",
        id_prefix="CNF-RPLY-",
        phases=frozenset(("cleanup", "consume", "parse", "verify")),
        categories=frozenset(("conflict", "permission", "precondition", "success", "validation")),
        retryable_must_be_false=True,
        required_scenarios=frozenset(
            (
                "aud_mismatch",
                "cleanup_unexpired_row",
                "compromised_kid",
                "cross_tenant_key",
                "digest_jti_collision",
                "duplicate_json_name",
                "empty_returning_spent",
                "exp_skew",
                "extra_segment",
                "iss_mismatch",
                "nbf_skew",
                "none_alg",
                "oversize",
                "purpose_mismatch",
                "restart_after_consume",
                "retired_kid",
                "unknown_alg",
                "unknown_kid",
            )
        ),
        required_consumers=(
            "ConfirmationToken.php",
            "confirmation_token.dart",
            "HmacTokenSigner.php",
            "hmac_token_signer.dart",
            "TokenSigner.php",
            "token_signer.dart",
            "ConfirmationProtocol.php",
            "confirmation_protocol.dart",
            "ConfirmationService.php",
            "confirmation_service.dart",
            "TenantHmacTokenSigner.php",
            "SliceConfirmationDependencies.php",
            "ReferenceConfirmationServiceFactory.php",
            "ConfirmationProtocolTest.php",
            "confirmation_protocol_test.dart",
            "PSR-4",
            "agentools.dart",
        ),
        refusal_codes=frozenset(()),
    ),
    ManifestSpec(
        name="event_store",
        path="fixtures/hardening/event-store-v1.json",
        schema_version="event-store-cases/v1",
        id_prefix="EVT-STORE-",
        phases=frozenset(("append", "audit", "collision", "load", "metrics", "pagination", "replay", "snapshot")),
        categories=frozenset(("budget", "conflict", "permission", "precondition", "success", "validation")),
        retryable_must_be_false=False,
        required_scenarios=frozenset(
            (
                "append_one_winner_of_fifty",
                "atomic_two_event_batch_rollback",
                "duplicate_id_in_batch",
                "empty_batch",
                "identical_replay",
                "metric_label_deny_tenant_action",
                "page_abut_no_skip",
                "page_limit_over_1000_reject",
                "partial_overlap",
                "payload_collision",
                "secret_pii_audit_reject",
                "seq_derived_event_id_reject",
                "snapshot_hash_mismatch_discard",
            )
        ),
        required_consumers=(
            "EventLog.php",
            "event_log.dart",
            "InMemoryEventLog.php",
            "in_memory_event_log.dart",
            "SqliteEventLog.php",
            "JournalAppender.php",
            "journal_appender.dart",
            "AuditEventFactory.php",
            "audit_event_factory.dart",
            "ActionJournal.php",
            "action_journal.dart",
            "ActionSnapshot.php",
            "action_snapshot.dart",
            "SessionStateProjection.php",
            "session_state_projection.dart",
            "SdkConformanceEngine.php",
            "SqliteJournalExercise.php",
            "CollectingAuditSink.php",
            "PersistenceContractsTest.php",
            "persistence_contracts_test.dart",
            "SqliteEventLogTest.php",
            "LongOperationCoordinator.php",
            "EffectCommitter.php",
            "PSR-4",
            "agentools.dart",
        ),
        refusal_codes=frozenset(
            (
                "agentools.budget.event_page_limit",
                "agentools.conflict.event_batch_partial_overlap",
                "agentools.conflict.event_id_collision",
                "agentools.conflict.version_conflict",
                "agentools.validation.audit_forbidden_field",
                "agentools.validation.event_batch_empty",
                "agentools.validation.event_batch_limit",
                "agentools.validation.event_id_duplicate_in_batch",
                "agentools.validation.event_id_seq_derived",
                "agentools.validation.event_stream_identity",
                "agentools.validation.metric_label_forbidden",
            )
        ),
    ),
    ManifestSpec(
        name="idempotency_lease",
        path="fixtures/hardening/idempotency-lease-v1.json",
        schema_version="idempotency-lease-cases/v1",
        id_prefix="IDE-LEASE-",
        phases=frozenset(("acquire", "capability", "cleanup", "complete", "fail", "heartbeat")),
        categories=frozenset(("conflict", "permission", "precondition", "success", "validation")),
        retryable_must_be_false=False,
        required_scenarios=frozenset(
            (
                "acquire_one_winner_of_fifty",
                "at_most_once_takeover_stores_ambiguous",
                "completed_error_replay",
                "completed_expiry_becomes_new",
                "fingerprint_reuse",
                "high_risk_unknown_deny_before_insert",
                "in_flight_immediate",
                "in_progress_survives_record_ttl",
                "native_key_passes_same_key",
                "stale_complete_lost_lease",
                "stale_fail_lost_lease",
                "stale_heartbeat_lost_lease",
                "takeover_after_expiry",
            )
        ),
        required_consumers=(
            "IdempotencyStore.php",
            "idempotency_store.dart",
            "InMemoryDeduplicationStore.php",
            "in_memory_deduplication_store.dart",
            "SqliteIdempotencyStore.php",
            "DeduplicationResolution.php",
            "deduplication_resolution.dart",
            "ScenarioRunner.php",
            "scenario_runner.dart",
            "SliceToolCoordinator.php",
            "SliceToolCoordinatorFactory.php",
            "InMemoryDeduplicationStoreTest.php",
            "in_memory_deduplication_store_test.dart",
            "SqliteIdempotencyStoreTest.php",
            "ToolErrorCode.php",
            "idempotency_error_codes.dart",
            "PSR-4",
            "agentools.dart",
        ),
        refusal_codes=frozenset(
            (
                "agentools.conflict.idempotency_in_flight",
                "agentools.conflict.idempotency_lost_lease",
                "agentools.precondition.idempotency_ambiguous_effect",
                "agentools.precondition.idempotency_capability_unknown",
                "agentools.validation.idempotency_key_missing",
                "agentools.validation.idempotency_key_reuse",
            )
        ),
    ),
)


def repository_file_names(root: Path) -> frozenset[str]:
    """Collect every file name once instead of globbing the tree per consumer."""
    names: set[str] = set()
    for _, directories, files in os.walk(root):
        directories[:] = [name for name in directories if name not in SKIPPED_DIRECTORIES]
        names.update(files)
    return frozenset(names)


def consumer_present(root: Path, consumer: str, file_names: frozenset[str]) -> bool:
    if consumer == "PSR-4":
        return "psr-4" in (root / "php/composer.json").read_text(encoding="utf-8").lower()
    if consumer == "agentools.dart":
        return (root / "dart/agentools/lib/agentools.dart").is_file()
    return consumer in file_names


def _is_text(value: object) -> bool:
    return isinstance(value, str) and bool(value)


def case_errors(spec: ManifestSpec, case: object) -> list[str]:
    if not isinstance(case, dict):
        return [f"{spec.name}: case must be an object"]
    label = f"{spec.name}:{case.get('id')}"
    errors: list[str] = []
    case_id = case.get("id")
    if not (isinstance(case_id, str) and case_id.startswith(spec.id_prefix)):
        errors.append(f"{label}: id must start with {spec.id_prefix}")
    if not _is_text(case.get("scenario")):
        errors.append(f"{label}: scenario must be a non-empty string")
    if case.get("phase") not in spec.phases:
        errors.append(f"{label}: unknown phase {case.get('phase')!r}")
    if case.get("category") not in spec.categories:
        errors.append(f"{label}: unknown category {case.get('category')!r}")
    if case.get("result") not in RESULTS:
        errors.append(f"{label}: result must be allow or deny")
    retryable = case.get("retryable")
    if spec.retryable_must_be_false:
        if retryable is not False:
            errors.append(f"{label}: retryable must be false")
    elif not isinstance(retryable, bool):
        errors.append(f"{label}: retryable must be a boolean")
    if not _is_text(case.get("trust_seam")):
        errors.append(f"{label}: trust_seam must be a non-empty string")
    if case.get("applicability") != ["php", "dart"]:
        errors.append(f"{label}: applicability must be [php, dart]")
    if not _is_text(case.get("semantic_code")):
        errors.append(f"{label}: semantic_code must be a non-empty string")
    return errors


def manifest_errors(spec: ManifestSpec, root: Path, file_names: frozenset[str]) -> tuple[int, list[str]]:
    document: Any = json.loads((root / spec.path).read_text(encoding="utf-8"))
    if document.get("schema_version") != spec.schema_version:
        return 0, [f"{spec.name}: schema_version must be {spec.schema_version}"]
    cases = document.get("cases")
    if not isinstance(cases, list) or not cases:
        return 0, [f"{spec.name}: cases must be a non-empty array"]
    errors: list[str] = []
    for case in cases:
        errors.extend(case_errors(spec, case))
    valid = [case for case in cases if isinstance(case, dict)]
    ids = [case.get("id") for case in valid]
    if len(ids) != len(set(ids)):
        errors.append(f"{spec.name}: case ids must be unique")
    scenarios = {case.get("scenario") for case in valid}
    missing = sorted(spec.required_scenarios - scenarios)
    if missing:
        errors.append(f"{spec.name}: missing required scenarios {missing}")
    mapped = {case.get("semantic_code") for case in valid if case.get("semantic_code") != "ok"}
    unmapped = sorted(spec.refusal_codes - mapped)
    if unmapped:
        errors.append(f"{spec.name}: refusal codes without a case {unmapped}")
    for consumer in spec.required_consumers:
        if not consumer_present(root, consumer, file_names):
            errors.append(f"{spec.name}: missing consumer {consumer}")
    return len(cases), errors


def validate(specs: Iterable[ManifestSpec] = SPECS, root: Path = ROOT) -> tuple[dict[str, int], list[str]]:
    file_names = repository_file_names(root)
    counts: dict[str, int] = {}
    errors: list[str] = []
    for spec in specs:
        count, spec_errors = manifest_errors(spec, root, file_names)
        counts[spec.name] = count
        errors.extend(spec_errors)
    return counts, errors


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--only",
        choices=[spec.name for spec in SPECS],
        action="append",
        help="validate only the named manifest (repeatable)",
    )
    args = parser.parse_args(argv)
    selected = [spec for spec in SPECS if not args.only or spec.name in args.only]
    counts, errors = validate(selected)
    print(json.dumps({"cases": counts, "errors": errors, "status": "red" if errors else "green"}, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
