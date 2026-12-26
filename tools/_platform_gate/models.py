"""Core constants, Suite dataclass, GateError, and hashing helpers for platform_gate."""

from __future__ import annotations

import hashlib
import subprocess
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


CORE = "packages/agentools-core"


TESTING = "packages/agentools-testing"


TIERS = {"design-schema", "unit", "contract-scripted", "isolated-postgres",
         "local-host-e2e", "live-provider", "product-pilot"}


# Explicit, independent of discovery: removing a test must make the gate red.
SELF_CASES = tuple("GateTests.test_" + name for name in (
    "sdk_full_parity_registry", "bootstrap_recovery_rejects_missing_partitions", "baseline_incidents_registry", "qualification_rollout_registry", "operations_registry", "observability_registry", "evaluation_registry", "host_e2e_registry", "second_host_registry", "host_registry", "architecture_fixture", "boundary_current_tree", "boundary_missing_source",
    "boundary_production_testing", "boundary_duplicate_owner", "boundary_core_dependency",
    "boundary_autoload_escape", "boundary_transitive_testing", "boundary_namespace_path",
    "boundary_production_source", "contradictory_totals",
    "sdk_adapter_registry", "model_transport_registry", "runtime_registry", "read_journey_registry", "action_submit_registry", "confirmation_write_registry", "effect_reconcile_registry", "cancellation_resolution_registry", "write_recovery_registry", "laravel_composition_registry", "platform_definitions_registry", "composition_testing_registry", "filament_registry", "scheduler_registry", "platform_registry", "fsm_registry", "testkit_registry", "pg_schema_registry", "pg_intake_registry", "pg_claims_outbox_registry", "pg_action_journal_registry", "pg_isolation_retention_registry", "aggregate_preflight",
    "usage_registry", "usage_reservations_registry", "cache_manager_registry", "provider_fallback_registry", "routing_registry", "knowledge_ingest_registry", "knowledge_retrieval_registry", "knowledge_invalidation_registry", "knowledge_journey_registry", "profile_publish_registry", "profile_admin_registry", "profile_merge_registry", "skill_selection_registry", "context_compiler_registry", "history_memory_registry", "context_guards_registry", "cli_missing_suite", "cli_wrong_mode", "cli_missing_pg_isolation", "cli_future_commands",
    "exact_cases", "zero_cases", "skips", "failure", "duplicate_cases", "extra_cases",
    "missing_cases", "mode_mismatch", "tier_mismatch", "unknown_status", "malformed_report",
    "pg_proof_missing", "pg_case_set", "runner_nonzero", "missing_dependency",
    "missing_runner", "receipt_hashes", "timeout", "live_refused",
))


@dataclass(frozen=True)
class Suite:
    owner: str
    mode: str
    tier: str
    cases: tuple[str, ...]
    command: tuple[str, ...]
    dependencies: tuple[str, ...]
    requires_pg: bool = False


class GateError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise GateError(message)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def utc():
    return datetime.now(UTC).isoformat()


def tool_version(command):
    try:
        process = subprocess.run(command, text=True, capture_output=True, timeout=10)
        return {"command": command, "exit": process.returncode,
                "version": process.stdout.splitlines()[0] if process.stdout else process.stderr.strip()}
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"command": command, "unavailable": str(error)}


def hashes(root: Path, paths):
    result = {}
    for path in paths:
        file = root / path
        require(file.is_file(), f"missing dependency: {path}")
        result[path] = digest(file.read_bytes())
    return result
