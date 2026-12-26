"""Registered platform gate suites, case lists, and input manifests."""

from __future__ import annotations

import sys

from tools._platform_gate.models import CORE, ROOT, SELF_CASES, TESTING, Suite

# Keys are (name, partition). Future owners add their actual suites here, never
# substitute gate-self or contract tests for a durable partition.
SUITES = {
    ("gate-self", "test"): Suite("platform-tooling", "tooling-self", "unit", SELF_CASES,
        (sys.executable, "-B", "tools/tests/test_platform_gate.py", "--report"),
        ("tools/platform_gate.py", "tools/tests/test_platform_gate.py",
         f"{TESTING}/fixtures/architecture.json", f"{TESTING}/bin/php-tokens.php")),
    ("core-smoke", "test"): Suite("platform-tooling", "unit", "unit", ("core.exception",),
        ("php", f"{CORE}/tests/smoke.php"),
        (f"{CORE}/composer.json", f"{CORE}/composer.lock", f"{CORE}/vendor/autoload.php",
         f"{CORE}/tests/smoke.php", f"{CORE}/src/Common/IntegrityConflict.php")),
    ("testing-smoke", "test"): Suite("platform-tooling", "unit", "unit",
        ("testing.result", "testing.invalid-result"), ("php", f"{TESTING}/tests/smoke.php"),
        (f"{TESTING}/composer.json", f"{TESTING}/composer.lock", f"{TESTING}/vendor/autoload.php",
         f"{TESTING}/tests/smoke.php", f"{TESTING}/src/CaseResult.php")),
    ("no-dev-smoke", "test"): Suite("platform-tooling", "production-no-dev", "unit", ("packaging.no-dev",),
        ("php", f"{TESTING}/tests/no-dev/check.php"),
        (f"{TESTING}/tests/no-dev/composer.json", f"{TESTING}/tests/no-dev/composer.lock",
         f"{TESTING}/tests/no-dev/vendor/autoload.php", f"{TESTING}/tests/no-dev/check.php")),
}


CONTRACT_CASES = (
    'identity.dated-opaque-preserved',
    'context.actor-refresh',
    'request.direct-actions',
    'request.stable-hash',
    'request.tenant-denied',
    'request.registry-not-class-loader',
    'proposal.saved-confirmation-mapping',
    'delivery.saved-response-binding',
    'invocation.fallback-new-identity',
    'run.graph-contract',
    'error.taxonomy-contract',
    'identity.replay',
    'identity.hash-conflict',
    'identity.tenant-instance-scope',
    'identity.cross-tenant-rejected',
    'identity.invocation-attempt',
    'identity.proposal-saved-key',
    'identity.effect-owner-conflict',
    'identity.delivery-version-destination',
    'identity.usage-version',
    'identity.occurrence-utc',
    'identity.invalid-id-hash',
    'context.trusted-factory',
    'context.browser-flags-rejected',
    'context.tenant-mismatch',
    'context.revoke-overrides-pin',
    'context.policy-refresh',
    'context.scope-binding',
    'context.worker-tenant-switch',
    'context.immutable',
    'run.closed-fsm',
    'run.terminal-late-callback',
    'run.stale-version-epoch',
    'run.unknown-not-terminal',
    'run.cancel-unresolved',
    'run.resolution-tenant',
    'action.alc-projection',
    'action.mapping-not-dispatch-authority',
    'jcs.existing-encoder-vectors',
    'jcs.duplicate-and-object-array',
    'jcs.order-invariance',
    'jcs.scope-domain-separation',
    'jcs.unsafe-number-rejected',
    'error.closed-vocabulary',
    'error.unknown-retry-forbidden',
    'error.retry-taxonomy',
    'error.public-redaction',
    'error.dated-contextual-mapping',
    'receipt.unknown-distinct',
    'receipt.known-observation',
    'receipt.cross-tenant',
    'usage.null-versus-zero',
    'usage.same-version-conflict',
    'profile.immutable-pin',
    'receipt.no-new-wire-status',
    'schema-control.required-case-set',
    'schema-control.missing-document',
    'schema-control.actual-schema',
    'schema-control.rejection-reason',
    'schema-control.declared-partitions',
)


SPEC_CASES = (
    'schema.35-direct-action-request',
    'schema.36-proposal-binding',
    'schema.37-delivery-intent',
    'schema.38-invocation-fallback',
    'schema.39-definition-fqn-rejected',
    'schema.40-action-tenant-mismatch',
    'schema.01-trusted-input',
    'schema.02-stale-context',
    'schema.03-untrusted-browser-context',
    'schema.04-accepted-turn',
    'schema.05-action-receipt',
    'schema.06-unknown-invocation',
    'schema.07-partial-usage',
    'schema.08-context-snapshot',
    'schema.09-unknown-effect-reconcile',
    'schema.10-confirmation-input-substitution',
    'schema.11-lease-expiry-blind-retry',
    'schema.12-stale-worker-write',
    'schema.13-owner-revoke-before-write',
    'schema.14-trusted-envelope',
    'schema.15-normalized-response',
    'schema.16-bundle-pin',
    'schema.17-utc-instant',
    'schema.18-checkpoint',
    'schema.19-effect-request',
    'schema.20-public-error',
    'schema.21-observed-zero-usage',
    'schema.22-known-effect',
    'schema.23-browser-input',
    'schema.24-tenant-mismatch',
    'schema.25-unstable-payload-field',
    'schema.26-unknown-as-known',
    'schema.27-public-secret-field',
    'schema.28-unknown-terminal',
    'schema.29-non-utc-time',
    'schema.30-invalid-calendar',
    'schema.31-missing-is-not-zero',
    'schema.32-no-new-action-status',
    'schema.33-version-conflict',
    'schema.34-unknown-cancellation',
)


PLATFORM_INPUTS = tuple(str(p.relative_to(ROOT)) for base in
    (ROOT / CORE / "src", ROOT / CORE / "tests/Common", ROOT / "spec/platform/v1",
     ROOT / "fixtures/platform/v1/contracts") for p in sorted(base.rglob("*"))
    if p.is_file() and p.suffix in {".php", ".json"}) + (
        f"{CORE}/composer.json", f"{CORE}/composer.lock", f"{CORE}/vendor/autoload.php",
        "php/composer.json", "php/composer.lock", "php/vendor/autoload.php",
        "php/src/Schema/Canonicalizer.php", "php/src/Schema/PublishedSchemaValidator.php",
        "php/src/Action/ActionStatus.php", "php/src/Error/ToolErrorCode.php",
        "spec/v1/schema/lifecycle-event.json", "spec/v1/schema/effect-registry.json",
        "spec/platform/v1/schema/contracts.json", "fixtures/platform/v1/contracts/manifest.json",
        "spec/platform/v1/fixture-cases.json")


SUITES.update({
    ("contracts", "test"): Suite("platform-contracts", "contract-scripted", "contract-scripted", CONTRACT_CASES,
        ("php", f"{CORE}/tests/Common/run.php"), PLATFORM_INPUTS),
    ("platform-spec", "check-spec"): Suite("platform-contracts", "schema-profile", "design-schema", SPEC_CASES,
        ("php", f"{CORE}/tests/Common/spec.php"), PLATFORM_INPUTS),
    ("contracts-no-dev", "test"): Suite("platform-contracts", "production-no-dev", "unit", ("packaging.new-core-no-sdk",),
        ("php", f"{CORE}/tests/Common/no_dev.php"),
        (f"{CORE}/tests/Common/no_dev.php", f"{TESTING}/tests/no-dev/composer.lock",
         f"{TESTING}/tests/no-dev/vendor/autoload.php")),
})


FSM_CASES = (
    'run.all-transition-pairs', 'RUN-007', 'V2ALL-STATES-POSITIVE',
    'V2ALL-STATES-NEGATIVE', 'V2ALL-STATES-FAULT', 'run.command-bindings',
    'V2ALL-CATALOG-POSITIVE', 'V2ALL-CATALOG-NEGATIVE', 'V2ALL-CATALOG-FAULT',
    'registry.hash-content-and-policy', 'facade.accepted-replay-conflict',
    'facade.guards-before-submit', 'facade.retry-current-restrictions',
    'facade.tenant-and-result-binding', 'action.dated-mapping-and-unknown',
    'facade.cancel-reconcile-no-effect-loop',
)


FSM_INPUTS = PLATFORM_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'tests/Runtime', ROOT / CORE / 'tests/Actions',
    ROOT / 'fixtures/platform/v1/fsm') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.json'}) + (
        f'{CORE}/tests/Runtime/run.php', 'fixtures/platform/v1/fsm/run-v1.json',
        'php/src/Action/ActionJournal.php', 'php/src/Action/ActionReducer.php',
        'php/src/Action/ActionEvent.php', 'php/src/Action/Actor.php',
        'spec/platform/v1/runtime/contract.json',
    )


SUITES[("fsm-registry", "test")] = Suite("fsm-registry", "unit", "unit", FSM_CASES,
    ("php", f"{CORE}/tests/Runtime/run.php"), FSM_INPUTS)


TESTKIT_PARITY_CASES = (
    'testkit.clock-random', 'testkit.transport-boundaries', 'testkit.owner-lookup-unknown',
    'testkit.disclosure-revocation-isolation', 'testkit.real-facade-guards',
    'testkit.real-confirmation-guards', 'testkit.commit-crash-replay',
    'testkit.scheduler-repeatable-fail-closed', 'testkit.real-dedup-unknown-effect',
    'portable.action.complete', 'portable.action.wait-cancel', 'portable.action.unknown-kind',
    'portable.action.unknown-effect', 'portable.action.terminal-late', 'portable.action.stale-epoch',
    'portable.action.invalid-cancel', 'portable.action.version-cas', 'portable.usage.partial',
    'portable.usage.zero', 'portable.usage.missing-not-zero', 'portable.action.receipt',
    'portable.action.closed-wire', 'portable.error.unknown-not-known',
    'CompatibilityTests.test_case_set', 'CompatibilityTests.test_missing_consumer',
    'CompatibilityTests.test_tiers', 'CompatibilityTests.test_observed',
    'CompatibilityTests.test_drift', 'CompatibilityTests.test_applicability',
    'compatibility.current-semantic-parity', 'compatibility.current-revision-lock',
)


TESTKIT_INPUTS = FSM_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / TESTING / 'src', ROOT / TESTING / 'tests', ROOT / 'conformance/platform',
    ROOT / 'fixtures/platform/v1/compatibility', ROOT / 'fixtures/platform/v1/testkit',
    ROOT / 'php/src/Action', ROOT / 'php/src/Confirmation', ROOT / 'php/src/Idempotency',
    ROOT / 'dart/agentools/lib/src/journal', ROOT / 'dart/agentools/lib/src/schema')
    for p in sorted(base.rglob('*')) if p.is_file() and 'vendor' not in p.parts
    and p.suffix in {'.php', '.dart', '.json', '.py'}) + (
        f'{TESTING}/composer.json', f'{TESTING}/composer.lock', f'{TESTING}/vendor/autoload.php',
        f'{TESTING}/tests/run.php', 'conformance/platform/harness.py',
        'conformance/platform/worker.php', 'conformance/platform/worker.dart',
        'conformance/platform/test_harness.py', 'conformance/platform/profile.php',
        'conformance/platform/compare.php', 'conformance/vendor/autoload.php',
        'conformance/composer.lock', 'conformance/src/Conformance/SemanticParity.php',
        'php/conformance/semantic_profile.php', 'dart/agentools/conformance/semantic_profile.dart',
        'dart/agentools/pubspec.lock', 'dart/agentools/.dart_tool/package_config.json',
        'spec/v1/semantic-manifest.json', 'spec/v1/revision.lock.json', 'tools/revision_lock.py',
        'fixtures/platform/v1/compatibility/vectors.json',
        'fixtures/platform/v1/compatibility/applicability.json',
    )


SUITES[("testkit-parity", "test")] = Suite("testkit-parity", "contract-scripted", "contract-scripted",
    TESTKIT_PARITY_CASES, (sys.executable, '-B', 'conformance/platform/harness.py'), TESTKIT_INPUTS)


POSTGRES = 'packages/agentools-postgres'


PG_SCHEMA_CASES = tuple('pg-schema.' + name for name in (
    'testCleanInstallAndReapply', 'testCatalogKeysIndexesAndNullability',
    'testUnsafeLifecycleRefusedBeforeMutation', 'testCrossTenantForeignKeysRejected',
    'testStableIdentitiesAndHashConflicts', 'testActiveRunAndUnknownRemainUnresolved',
    'testVersionCasAndFractionalDbClock', 'testBoundedCheckpointAndNullableUsage',
    'testRetentionProtectsUnresolvedAndKeepsTombstone', 'testMigrationChecksumAndHistoryGuard',
    'testDeliveryResolutionRequiresBoundLatestReceipt',
    'testFailedUpgradeRollsBackDdlAndHistory', 'testReapplyIsNoopAndRefusesCallerTransaction',
))


PG_SCHEMA_INPUTS = tuple(f'{POSTGRES}/{path}' for path in (
    'composer.json', 'composer.lock', 'phpunit.xml', 'phpstan.neon', 'vendor/autoload.php',
    'vendor/bin/phpunit', 'src/Migrator.php', 'src/MigrationException.php',
    'schema/v1.sql',
    'tests/IsolatedDatabase.php', 'tests/SchemaTest.php', 'tests/run.py',
)) + ('tools/storage_chaos.py', 'tools/platform_gate.py')


SUITES[('pg-schema', 'pg-test')] = Suite('pg-schema', 'isolated-postgres', 'isolated-postgres',
    PG_SCHEMA_CASES, (sys.executable, '-B', f'{POSTGRES}/tests/run.py'), PG_SCHEMA_INPUTS, requires_pg=True)


PG_INTAKE_CASES = (
    'RUN-001', 'RUN-002', 'V2-P3-2-INTAKE-FAULT', 'V2ALL-IDENTITY-POSITIVE',
    'V2ALL-IDENTITY-NEGATIVE', 'V2ALL-IDENTITY-FAULT',
    'pg-intake.testSessionAndInstanceScope', 'pg-intake.testTenantWorkerResetAndAccess',
    'pg-intake.testStaleContextBeforeAdvance', 'pg-intake.testAtomicRollbackAtEveryBoundary',
    'pg-intake.testActiveRunAndCallerTransactionBoundary',
)


PG_INTAKE_INPUTS = PG_SCHEMA_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / POSTGRES / 'src/Runtime', ROOT / POSTGRES / 'src/Inbox',
    ROOT / POSTGRES / 'tests/Runtime') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.py', '.xml'}) + (
        f'{CORE}/composer.json', f'{CORE}/composer.lock',
        f'{POSTGRES}/vendor/agentools/platform-core/src/Common/IdentityKeys.php',
        f'{POSTGRES}/vendor/agentools/sdk/src/Schema/Canonicalizer.php',
        'php/composer.json', 'php/composer.lock',
    ) + tuple(str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src/Common', ROOT / CORE / 'src/Security', ROOT / CORE / 'src/Context')
        for p in sorted(base.rglob('*.php')))


SUITES[('pg-intake', 'pg-test')] = Suite('pg-intake', 'isolated-postgres', 'isolated-postgres',
    PG_INTAKE_CASES, (sys.executable, '-B', f'{POSTGRES}/tests/Runtime/run.py'), PG_INTAKE_INPUTS, requires_pg=True)


PG_CLAIMS_OUTBOX_CASES = (
    'RUN-003', 'RUN-004', 'V2-P3-3-WAKE-POS', 'V2-P3-3-WAKE-NEG', 'V2-P3-3-CLAIM-POS',
    'V2ALL-STORAGE-POSITIVE', 'V2ALL-STORAGE-NEGATIVE', 'V2ALL-STORAGE-FAULT',
    'pg-claims-outbox.testBoundedRecoveryAndDeadletter',
    'pg-claims-outbox.testRetrySameKeyAndCurrentGuards',
    'pg-claims-outbox.testSkipLockedAndAuthoritativeEvidence',
)


PG_CLAIMS_OUTBOX_INPUTS = PG_INTAKE_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / POSTGRES / 'src/Claims', ROOT / POSTGRES / 'src/Outbox',
    ROOT / POSTGRES / 'tests/Concurrency') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.py', '.xml', '.md'})


SUITES[('pg-claims-outbox', 'pg-test')] = Suite('pg-claims-outbox', 'isolated-postgres', 'isolated-postgres',
    PG_CLAIMS_OUTBOX_CASES, (sys.executable, '-B', f'{POSTGRES}/tests/Concurrency/run.py'),
    PG_CLAIMS_OUTBOX_INPUTS, requires_pg=True)


PG_ACTION_JOURNAL_CASES = (
    'ACT-001', 'ACT-005', 'V2-P3-4-INTENT-POS', 'V2ALL-JOURNAL-POSITIVE',
    'V2ALL-JOURNAL-NEGATIVE', 'V2ALL-JOURNAL-FAULT',
    'pg-action-journal.testConcurrentAppendAndScope',
    'pg-action-journal.testParticipantAndSchemaQualification',
    'pg-action-journal.testCorruptionAndUnknownRemainUnresolved',
)


PG_ACTION_JOURNAL_INPUTS = PG_CLAIMS_OUTBOX_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / POSTGRES / 'src/Actions', ROOT / POSTGRES / 'tests/Actions',
    ROOT / 'fixtures/platform/v1/journal') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.py', '.xml', '.md', '.json'}) + (
        'php/src/Persistence/PdoPostgresEventStore.php',
        f'{POSTGRES}/vendor/agentools/sdk/src/Persistence/PdoPostgresEventStore.php',
        'fixtures/hardening/sql/event-store.v1.sql',
    ) + tuple(str(p.relative_to(ROOT)) for base in (
        ROOT / 'php/src/Action', ROOT / 'php/src/Persistence', ROOT / 'php/src/Effects') for p in sorted(base.rglob('*.php')))


SUITES[('pg-action-journal', 'pg-test')] = Suite('pg-action-journal', 'isolated-postgres', 'isolated-postgres',
    PG_ACTION_JOURNAL_CASES, (sys.executable, '-B', f'{POSTGRES}/tests/Actions/run.py'),
    tuple(dict.fromkeys(PG_ACTION_JOURNAL_INPUTS)), requires_pg=True)


PG_PAYLOAD_CASES = (
    'TEN-001', 'V2-P3-5-TENANT-POS', 'V2-P3-5-TENANT-FAULT',
    'V2ALL-TENANT-POSITIVE', 'V2ALL-TENANT-NEGATIVE', 'V2ALL-TENANT-FAULT',
    'pg-isolation-retention.testRetentionProtectsUnresolvedAndPurgesCopies',
    'pg-isolation-retention.testResolverFailuresAuditAndRevoke',
    'pg-isolation-retention.testReadPurgeDisclosureFence',
    'pg-isolation-retention.testPurgeRequiresDeliveryReceiptBoundToIntent',
    'pg-isolation-retention.testBoundsDoNotReplaceCurrentSourceAuthority',
    'pg-isolation-retention.testHoldAuthorityCannotCrossSessionsOrEraseItsHistory',
    'pg-isolation-retention.testHoldsSurviveRestartAndPurgeAllRegisteredCopies',
    'pg-isolation-retention.testOrphanScanAndCrashAfterPhysicalPurgeReconcileWithoutResurrection',
    'pg-isolation-retention.testExpiryScanIncludesUnknownDeliveryButCannotAuthorizeItsErasure',
    'pg-isolation-retention.testParallelPlanDirectActionInputRemainsUnresolvedAndCannotLinkAfterPurge',
    'pg-isolation-retention.testAllSevenStoresEraseBytesBeforeDurableCompletionAndCannotReopen',
    'pg-isolation-retention.testEmptyCoverageForeignScopeAndChangedOperationNeverProduceCompletion',
    'pg-isolation-retention.testHoldAndLostPhysicalDeletionAckReconcileAfterRestart',
    'pg-isolation-retention.testBoundedCleanupCompletesOnlyAfterAllPayloads',
    'pg-isolation-retention.testActualProcessCrashBeforeRenameRetainsHandleProvenanceAndPurgeCleansStaging',
)


PG_ISOLATION_RETENTION_CASES = PG_SCHEMA_CASES + PG_INTAKE_CASES + PG_CLAIMS_OUTBOX_CASES + PG_ACTION_JOURNAL_CASES + PG_PAYLOAD_CASES


PG_ISOLATION_RETENTION_INPUTS = PG_ACTION_JOURNAL_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / POSTGRES / 'src/Payloads', ROOT / POSTGRES / 'tests/Isolation') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.py', '.xml', '.md'}) + (
        f'{POSTGRES}/tests/no_dev.py', 'docs/platform/storage.md',
    )


SUITES[('pg-isolation-retention', 'pg-test')] = Suite('pg-isolation-retention', 'isolated-postgres', 'isolated-postgres',
    PG_ISOLATION_RETENTION_CASES, (sys.executable, '-B', f'{POSTGRES}/tests/Isolation/run.py'),
    tuple(dict.fromkeys(PG_ISOLATION_RETENTION_INPUTS)), requires_pg=True)


MODEL_TRANSPORT_CASES = ('CM-028', 'CM-029', 'CM-030', 'models.typed-request', 'models.typed-values-reject-invalid', 'models.tenant-bound-request', 'models.nullable-usage', 'models.response-metadata-refusal', 'models.normalized-errors', 'models.proposal-only', 'models.evidence-unknown-expired', 'models.cancel-deadline-before-io', 'models.provider-option-binding', 'models.stream-complete-identity', 'models.stream-missing-terminal-partial', 'models.stream-duplicate-gap-terminal', 'models.stream-proposal-conflict', 'models.legacy-exceptions-preserved', 'models.legacy-unsupported-before-respond', 'models.legacy-scenario-boundary')


MODEL_TRANSPORT_INPUTS = tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Models', ROOT / CORE / 'tests/Models',
    ROOT / 'php/src/Platform/Models', ROOT / 'spec/platform/v1/models',
    ROOT / 'fixtures/platform/v1/models') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.json', '.md'}) + (
        f'{CORE}/vendor/autoload.php', 'php/vendor/autoload.php',
        'php/src/Contracts/LlmPort.php', 'php/src/Scenario/ScenarioRunner.php',
        'php/reference/Adapters/ScriptedLlmPort.php',
        'php/reference/fixtures/llm/simple_tool_call.json',
        'dart/agentools/lib/platform_models.dart', 'dart/agentools/lib/src/platform/models.dart',
        'dart/agentools/test/platform/models_test.dart',
    )


SUITES[('model-transport', 'test')] = Suite('model-contract', 'contract-scripted', 'contract-scripted',
    MODEL_TRANSPORT_CASES, ('php', f'{CORE}/tests/Models/run.php'), MODEL_TRANSPORT_INPUTS)


# Acceptance names the same complete contract partition model-contract.
SUITES[('model-contract', 'test')] = SUITES[('model-transport', 'test')]


MODEL_ADAPTER = "packages/agentools-model-adapter"


SDK_ADAPTER_CASES = ('SDK-001', 'V2ALL-SDK-POSITIVE', 'V2ALL-SDK-NEGATIVE', 'V2ALL-SDK-FAULT', 'adapter.request-wire', 'adapter.optional-before-io', 'adapter.removed-generation-options', 'adapter.current-credential-bindings', 'adapter.revoke-before-send', 'adapter.cancel-deadline-fraction', 'adapter.schema-before-io', 'adapter.orphan-tool-result', 'adapter.usage-null-zero', 'adapter.proposal-hash-conflict', 'adapter.proposal-validation', 'adapter.structured-full-validation', 'adapter.refusal-truncation', 'adapter.http-errors-redacted', 'adapter.timeout-no-retry', 'adapter.unknown-protocol-result', 'adapter.stream-chunks-and-tools', 'adapter.stream-cancel-deadline-revoke', 'adapter.stream-timeout', 'adapter.stream-cumulative-not-summed', 'adapter.stream-block-and-id-conflicts', 'adapter.stream-extension-and-empty-tool', 'adapter.callback-retry-unknown-and-conflict', 'adapter.curl-streaming', 'adapter.curl-cancel-deadline-guard', 'adapter.curl-tls-and-redirect', 'adapter.production-no-dev')


SDK_ADAPTER_INPUTS = tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / MODEL_ADAPTER / 'src', ROOT / MODEL_ADAPTER / 'tests', ROOT / MODEL_ADAPTER / 'resources',
    ROOT / CORE / 'src/Models', ROOT / CORE / 'src/Common', ROOT / CORE / 'tests/Common',
    ROOT / TESTING / 'src/Models') for p in sorted(base.rglob('*'))
    if p.is_file() and (p.suffix in {'.php', '.py', '.json'} or p.name == 'LICENSE')) + (
        f'{MODEL_ADAPTER}/composer.json', f'{MODEL_ADAPTER}/composer.lock',
        f'{MODEL_ADAPTER}/phpstan.neon', f'{MODEL_ADAPTER}/vendor/autoload.php',
        f'{CORE}/composer.json', f'{TESTING}/composer.json',
        'spec/platform/v1/contract/sdk-capabilities.json', 'spec/platform/v1/contract/loop-ownership.json',
        'spec/platform/v1/contract/package-map.json', 'docs/platform/sdk-adapter.md',
    )


SUITES[('sdk-adapter', 'test')] = Suite('sdk-integration', 'contract-scripted', 'contract-scripted',
    SDK_ADAPTER_CASES, (sys.executable, '-B', f'{MODEL_ADAPTER}/tests/contract.py'), SDK_ADAPTER_INPUTS)


# Names of the owning adapter and its contract refer to the same exact partition.
SUITES[('model-adapter', 'test')] = SUITES[('sdk-adapter', 'test')]


SUITES[('sdk-contract', 'test')] = SUITES[('sdk-adapter', 'test')]


# Readiness requirements, not implemented suites. All are mandatory when selected.
REQUIRED = {
    "check-spec": (("platform-spec", "check-spec"),),
    "qualify": (("read", "e2e"), ("platform-durability", "pg-test")),
    "acceptance": (("platform-spec", "check-spec"), ("read", "e2e"),
                   ("platform-durability", "pg-test")),
    "doctor": (("platform-spec", "check-spec"), ("read", "e2e"),
               ("platform-durability", "pg-test")),
}


RUNTIME_CASES = (
    'runtime.bounds-and-serial-only', 'runtime.plan-and-explicit-replacement',
    'runtime.normalization-and-mapping-integrity', 'runtime.unknown-keeps-null-and-no-dispatch',
    'runtime.unknown-admission-is-not-admitted',
    'runtime.pre-provider-refusal-is-known-and-durable', 'runtime.pre-provider-exact-denial-types',
    'runtime.revocation-during-outbound-is-proven-not-sent',
    'runtime.provider-uncertainty-including-typed-errors-stays-unknown',
    'runtime.outbound-crash-does-not-become-refusal-or-resend',
    'runtime.refusal-persistence-failure-after-outbound-remains-uncertain',
    'runtime.refusal-persistence-before-outbound-does-not-invent-unknown',
    'runtime.refusal-does-not-disable-successful-exchanges',
    'runtime.refusal-replay-rejects-inconsistent-metadata',
)


RUNTIME_INPUTS = MODEL_TRANSPORT_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Runtime', ROOT / CORE / 'src/Budget', ROOT / CORE / 'tests/Runtime')
    for p in sorted(base.rglob('*.php')))


SUITES[('runtime', 'test')] = Suite('durable-runtime', 'unit', 'unit', RUNTIME_CASES,
    ('php', f'{CORE}/tests/Runtime/advance.php'), RUNTIME_INPUTS)


PG_MODEL_CASES = (
    'RUN-005', 'RUN-006', 'V2-P4-3-PROPOSAL-POS', 'V2-P4-3-PROPOSAL-NEG',
    'V2-P4-3-PROVIDER-POS', 'V2-P4-3-PROVIDER-NEG', 'V2ALL-RUN-POSITIVE',
    'V2ALL-RUN-NEGATIVE', 'V2ALL-RUN-FAULT', 'pg-models.testSecondHostReadExample',
    'pg-models.testFencingAndCompetingConnections', 'pg-models.testInvocationAndCostAndErrorBounds',
    'pg-models.testResultUsageRollback', 'pg-models.testResponseDeliveryRollback',
    'pg-models.testIdentityAndCurrentPermissionGuards', 'pg-models.testReadContinuationDoesNotReplayAction',
    'pg-models.testObservedZeroAndMissingCache', 'pg-models.testFractionalDeadlineBoundary',
    'pg-models.testPreProviderRefusalSurvivesRestartWithoutIntent',
    'pg-models.testPreProviderRefusalAfterIntentIsKnownFailure',
    'pg-models.testUnknownCannotBecomePreProviderRefusal',
    'pg-models.testRefusalCommitFailureAfterIntentRecoversUnknown',
)


PG_MODEL_INPUTS = PG_CLAIMS_OUTBOX_INPUTS + RUNTIME_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / POSTGRES / 'src/Models', ROOT / POSTGRES / 'tests/Models') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.py', '.xml', '.md'})


SUITES[('pg-runtime', 'pg-test')] = Suite('durable-runtime', 'isolated-postgres', 'isolated-postgres', PG_MODEL_CASES,
    (sys.executable, '-B', f'{POSTGRES}/tests/Models/run.py'), tuple(dict.fromkeys(PG_MODEL_INPUTS)), requires_pg=True)


SUITES[('pg-models', 'pg-test')] = SUITES[('pg-runtime', 'pg-test')]


# Acceptance uses one suite name for its core and isolated PostgreSQL partitions.
SUITES[('durable-invocation', 'test')] = SUITES[('runtime', 'test')]


SUITES[('durable-invocation', 'pg-test')] = SUITES[('pg-runtime', 'pg-test')]


CONTEXT_READ_CASES = (
    'context-read.pinned-manifest', 'context-read.mandatory-overflow', 'context-read.optional-pruning',
    'context-read.current-access-and-expiry', 'context-read.cross-tenant-and-purpose',
    'context-read.invalid-count-and-output-reserve', 'context-read.trust-and-classification-retained',
)


READ_JOURNEY_CASES = (
    'READ-001', 'READ-ALLOWLIST-NEG', 'READ-DISCLOSURE-NEG', 'READ-RECOVERY-FAULT',
    'READ-DELIVERY-FAULT', 'READ-DELIVERY-NEG', 'READ-IDENTITY-NEG', 'READ-GUARDS-NEG',
    'READ-SECOND-HOST', 'READ-EXAMPLE', 'READ-PRIVACY', 'READ-CONTEXT',
    'READ-F1-NOT-SENT', 'READ-F2-PRE-SEND',
)


READ_JOURNEY_INPUTS = tuple(dict.fromkeys(PG_MODEL_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'examples/platform/read-journey', ROOT / 'conformance/platform/read-journey',
    ROOT / CORE / 'src/Context', ROOT / CORE / 'tests/Context', ROOT / TESTING / 'tests/Journeys')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml', '.sql', '.md'}) + (
        f'{TESTING}/composer.json', f'{TESTING}/composer.lock', f'{TESTING}/phpstan.neon',
        f'{MODEL_ADAPTER}/.gitignore', 'tools/tests/test_platform_gate.py',
    )))


SUITES[('context-read', 'test')] = Suite('context-read', 'unit', 'unit', CONTEXT_READ_CASES,
    ('php', f'{CORE}/tests/Context/compiler.php'), READ_JOURNEY_INPUTS)


SUITES[('read-journey', 'e2e')] = Suite('context-read', 'local-host-e2e', 'local-host-e2e', READ_JOURNEY_CASES,
    (sys.executable, '-B', 'conformance/platform/read-journey/run.py'), READ_JOURNEY_INPUTS, requires_pg=True)


ACTION_SUBMIT_CASES = (
    'action.outcomes', 'facade.accepted-replay-conflict', 'facade.guards-before-submit',
    'facade.retry-current-restrictions', 'facade.tenant-and-result-binding',
    'action.dated-mapping-and-unknown', 'facade.cancel-reconcile-no-effect-loop',
    'V2ALL-CATALOG-POSITIVE', 'V2ALL-CATALOG-NEGATIVE', 'V2ALL-CATALOG-FAULT',
    'registry.hash-content-and-policy', 'dart.action.accepted-pending', 'dart.action.known-success',
    'dart.action.known-failure', 'dart.action.unknown-is-not-failed',
)


PG_ACTION_SUBMIT_CASES = (
    'ACT-SUBMIT-REPLAY', 'ACT-STATUS-DISCLOSURE', 'ACT-SUBMIT-GUARDS',
    'ACT-SUBMIT-ATOMIC', 'ACT-SUBMIT-PROPOSAL', 'ACT-SUBMIT-RACE',
    'ACT-SUBMIT-CRASH', 'ACT-STATUS-UNKNOWN', 'ACT-DIRECT-NO-MODEL',
)


ACTION_SUBMIT_INPUTS = tuple(dict.fromkeys(PG_ACTION_JOURNAL_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src/Actions', ROOT / CORE / 'tests/Actions',
        ROOT / 'examples/platform/direct-action', ROOT / 'fixtures/platform/v1/actions')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.dart', '.json', '.md'})
    + tuple(str(p.relative_to(ROOT)) for p in sorted((ROOT / POSTGRES / 'schema').glob('*.sql'))) + (
        # Keep the v1 schema mandatory even if discovery is empty.
        f'{POSTGRES}/schema/v1.sql',
        'dart/agentools/.dart_tool/package_config.json', 'dart/agentools/pubspec.lock',
        'dart/agentools/test/platform/action_submit_test.dart',
        'dart/agentools/lib/src/journal/action_reducer.dart', 'tools/tests/test_platform_gate.py',
    )))


SUITES[('action-submit', 'test')] = Suite('action-submit', 'unit', 'unit', ACTION_SUBMIT_CASES,
    (sys.executable, '-B', 'examples/platform/direct-action/tests/contract.py'), ACTION_SUBMIT_INPUTS)


SUITES[('action-submit', 'pg-test')] = Suite('action-submit', 'isolated-postgres', 'isolated-postgres', PG_ACTION_SUBMIT_CASES,
    (sys.executable, '-B', f'{POSTGRES}/tests/Actions/submit.py'), ACTION_SUBMIT_INPUTS, requires_pg=True)


CONFIRMATION_PORTABLE_NAMES = (
    'recipient', 'document', 'amount', 'caller-flags', 'scope', 'definition', 'policy',
    'actor', 'tenant', 'expired', 'replay', 'missing-proof', 'forged-voice',
)


CONFIRMATION_CASES = ('confirmation.binding-tuple', 'confirmation.no-caller-gate') + tuple(
    {'recipient': 'CNF-001', 'caller-flags': 'CNF-003'}.get(name, 'php.confirmation.' + name)
    for name in CONFIRMATION_PORTABLE_NAMES) + tuple('dart.confirmation.' + name for name in CONFIRMATION_PORTABLE_NAMES)


PG_CONFIRMATION_CASES = (
    'V2-P5-2-CONFIRM-POS', 'CNF-002', 'CNF-004', 'V2ALL-CONFIRM-NEGATIVE',
    'V2ALL-CONFIRM-POSITIVE', 'V2ALL-CONFIRM-FAULT', 'confirmation.atomic-journal-proof',
    'confirmation.cancel-compensation', 'confirmation.runnable-example',
    'confirmation.owner-commit-journal-failure', 'confirmation.owner-receipt-outage',
    'confirmation.owner-reconciliation-guards',
)


CONFIRMATION_INPUTS = tuple(dict.fromkeys(ACTION_SUBMIT_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / POSTGRES / 'src/Confirmation', ROOT / CORE / 'tests/Actions/Confirmation',
        ROOT / 'examples/platform/confirmed-write', ROOT / 'fixtures/platform/v1/confirmation',
        ROOT / 'php/src/Confirmation', ROOT / 'php/src/Contracts', ROOT / 'dart/agentools/lib/src/confirmation')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.dart', '.json', '.py', '.xml', '.md'}) + (
        f'{POSTGRES}/schema/v1.sql',
        'fixtures/platform/v1/confirmation/binding-map.json', 'fixtures/platform/v1/confirmation/bindings.json',
        'php/tests/Confirmation/PlatformBindingFixture.php', 'php/tests/Confirmation/PlatformBindingTest.php',
        'php/tests/Confirmation/platform-binding.php', 'dart/agentools/test/confirmation/platform_binding_test.dart',
    )))


SUITES[('confirmation-write', 'test')] = Suite('confirmation-write', 'contract-scripted', 'contract-scripted', CONFIRMATION_CASES,
    (sys.executable, '-B', f'{CORE}/tests/Actions/Confirmation/contract.py'), CONFIRMATION_INPUTS)


SUITES[('confirmation-write', 'pg-test')] = Suite('confirmation-write', 'isolated-postgres', 'isolated-postgres', PG_CONFIRMATION_CASES,
    (sys.executable, '-B', f'{CORE}/tests/Actions/Confirmation/pg.py'), CONFIRMATION_INPUTS, requires_pg=True)


EFFECT_CASES = ('effect.strategy-matrix', 'effect.typed-binding', 'effect.native-key-contract') + tuple(
    language + '.effect.' + name for language in ('php', 'dart')
    for name in ('pending', 'unknown', 'success', 'failure', 'takeover'))


PG_EFFECT_CASES = (
    'ACT-002', 'ACT-003', 'ACT-004', 'V2-P5-3-MANUAL-POS', 'V2-P5-3-LOOKUP-POS',
    'V2ALL-EFFECT-POSITIVE', 'V2ALL-EFFECT-NEGATIVE', 'V2ALL-EFFECT-FAULT',
    'effect.retry-bounds-cancellation', 'effect.projection-current-authority',
    'effect.native-unknown-retry', 'effect.read-absent-recovery',
    'effect.definition-current-policy',
    'effect.sigkill-after-owner-commit', 'effect.competing-recovery',
)


EFFECT_INPUTS = tuple(dict.fromkeys(CONFIRMATION_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src/Actions/Effects', ROOT / CORE / 'tests/Actions/Effects',
        ROOT / POSTGRES / 'src/Effects', ROOT / POSTGRES / 'tests/Effects',
        ROOT / TESTING / 'src/Owners', ROOT / 'fixtures/platform/v1/effects')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.json', '.py', '.xml', '.md'}) + (
        f'{POSTGRES}/schema/v1.sql',
        f'{POSTGRES}/tests/Effects/CrashTest.php', f'{POSTGRES}/tests/Effects/EffectsTest.php',
        f'{CORE}/tests/Actions/Effects/contract.php', f'{CORE}/tests/Actions/Effects/contract.py',
        'fixtures/platform/v1/effects/outcomes.json', 'fixtures/platform/v1/effects/strategies.json',
        'dart/agentools/test/platform/effect_recovery_test.dart',
    )))


SUITES[('effect-reconcile', 'test')] = Suite('effect-reconcile', 'contract-scripted', 'contract-scripted', EFFECT_CASES,
    (sys.executable, '-B', f'{CORE}/tests/Actions/Effects/contract.py'), EFFECT_INPUTS)


SUITES[('effect-reconcile', 'pg-test')] = Suite('effect-reconcile', 'isolated-postgres', 'isolated-postgres', PG_EFFECT_CASES,
    (sys.executable, '-B', f'{POSTGRES}/tests/Effects/run.py'), EFFECT_INPUTS, requires_pg=True)


CANCELLATION_CASES = ('cancellation.command-binding', 'cancellation.run-policy', 'cancellation.output-certainty') + tuple(
    language + '.cancel.' + name for language in ('php', 'dart')
    for name in ('unknown', 'late-success', 'completed-stop', 'before-io'))


PG_CANCELLATION_CASES = (
    'CANCEL-001', 'V2-P5-4-TTS-POS', 'V2ALL-CANCEL-POSITIVE', 'V2ALL-CANCEL-NEGATIVE', 'V2ALL-CANCEL-FAULT',
    'cancel.manual-atomic',
    'cancel.manual-cas-replay', 'cancel.authority-immutable-audit', 'cancel.source-closure-unknown',
    'cancel.explicit-compensation', 'cancel.compensation-guards', 'cancel.crash-after-commit', 'cancel.competing-commands',
)


CANCELLATION_INPUTS = tuple(dict.fromkeys(EFFECT_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src/Actions/Cancellation', ROOT / CORE / 'src/Runtime', ROOT / POSTGRES / 'src/Operations',
        ROOT / 'packages/agentools-laravel/src', ROOT / 'packages/agentools-laravel/tests', ROOT / 'fixtures/platform/v1/cancellation')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.json', '.py', '.xml', '.md'}) + (
        f'{POSTGRES}/schema/v1.sql', f'{POSTGRES}/src/Delivery/DeliveryRepository.php',
        'packages/agentools-laravel/composer.json', 'packages/agentools-laravel/composer.lock',
        'packages/agentools-laravel/vendor/autoload.php', 'packages/agentools-laravel/phpstan.neon',
        'packages/agentools-laravel/tests/Operations/contract.php', 'packages/agentools-laravel/tests/Operations/contract.py',
        'packages/agentools-laravel/tests/Operations/CancellationTest.php', 'packages/agentools-laravel/tests/Operations/CompensationTest.php',
        'packages/agentools-laravel/tests/Operations/RecoveryTest.php', 'packages/agentools-laravel/tests/Operations/run.py',
        'dart/agentools/test/platform/cancellation_test.dart', 'fixtures/platform/v1/cancellation/outcomes.json',
    )))


SUITES[('cancellation-resolution', 'test')] = Suite('cancellation-resolution', 'contract-scripted', 'contract-scripted', CANCELLATION_CASES,
    (sys.executable, '-B', 'packages/agentools-laravel/tests/Operations/contract.py'), CANCELLATION_INPUTS)


SUITES[('cancellation-resolution', 'pg-test')] = Suite('cancellation-resolution', 'isolated-postgres', 'isolated-postgres', PG_CANCELLATION_CASES,
    (sys.executable, '-B', 'packages/agentools-laravel/tests/Operations/run.py'), CANCELLATION_INPUTS, requires_pg=True)


WRITE_JOURNEY_CASES = ('WRITE-001', 'WRITE-DIRECT-PARITY', 'WRITE-REVOKE', 'WRITE-F2-OWNER-COMMIT',
    'WRITE-TENANT-INSTANCE', 'WRITE-CRASH-MATRIX', 'WRITE-ZOMBIE', 'WRITE-SOURCE-RACE', 'WRITE-DRAIN',
    'WRITE-ATOMIC-MATRIX', 'WRITE-ROLLBACK', 'WRITE-PRIVACY')


WRITE_RECOVERY_CASES = WRITE_JOURNEY_CASES + PG_CONFIRMATION_CASES + PG_EFFECT_CASES + PG_CANCELLATION_CASES


WRITE_BOUNDARIES = ('intake', 'signal-commit', 'wake', 'admission', 'invocation-intent', 'provider-commit',
    'payload-accepted', 'model-result', 'action-submit', 'preview', 'proof', 'confirmation', 'effect-intent',
    'owner-commit', 'effect-confirmed', 'delivery-intent', 'delivery-claim', 'destination-commit', 'delivery-receipt')


WRITE_ATOMIC_BOUNDARIES = ('model-result', 'action-submit', 'preview', 'effect-intent', 'delivery-intent', 'delivery-receipt')


PORTABLE_RECOVERY_IDS = ('effect.pending', 'effect.unknown', 'effect.success', 'effect.failure', 'effect.takeover', 'cancel.unknown', 'cancel.late-success', 'cancel.completed-stop', 'cancel.before-io', 'recovery.stale-epoch', 'recovery.version-conflict', 'recovery.terminal-late', 'recovery.unknown-kind', 'existing.confirmation.recipient', 'existing.confirmation.document', 'existing.confirmation.amount', 'existing.confirmation.caller-flags', 'existing.confirmation.scope', 'existing.confirmation.definition', 'existing.confirmation.policy', 'existing.confirmation.actor', 'existing.confirmation.tenant', 'existing.confirmation.expired', 'existing.confirmation.replay', 'existing.confirmation.missing-proof', 'existing.confirmation.forged-voice', 'recovery.confirmation.ui', 'recovery.confirmation.voice', 'recovery.confirmation.before-expiry', 'recovery.confirmation.at-expiry', 'recovery.confirmation.consume-after-denial', 'recovery.retry.native', 'recovery.retry.read-missing', 'recovery.retry.read-absent', 'recovery.retry.read-found', 'recovery.retry.at-most-once', 'recovery.retry.unsupported', 'recovery.retry.hash-conflict', 'recovery.retry.in-flight')


PORTABLE_RECOVERY_CASES = tuple(consumer + '.' + case for consumer in ('reference', 'php-sdk', 'dart-sdk') for case in PORTABLE_RECOVERY_IDS)


WRITE_RECOVERY_INPUTS = tuple(dict.fromkeys(CANCELLATION_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (ROOT / 'conformance/platform/write-journey', ROOT / 'fixtures/platform/v1/recovery', ROOT / 'php/tests/Recovery')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml', '.sql', '.md', '.neon'}) + (
        'conformance/platform/write-journey/e2e.py', 'conformance/platform/write-journey/full.xml',
        'conformance/platform/write-journey/parity.py', 'conformance/platform/write-journey/RecoveryTest.php',
        'fixtures/platform/v1/recovery/portable.json', 'fixtures/platform/v1/recovery/write-matrix.json',
        'dart/agentools/test/platform/write_recovery_test.dart', 'dart/agentools/test/platform/write_recovery_worker.dart',
        'php/tests/Recovery/PortableRecovery.php', 'php/tests/Recovery/worker.php',
    )))


SUITES[('write-recovery', 'test')] = Suite('write-recovery', 'contract-scripted', 'contract-scripted', PORTABLE_RECOVERY_CASES,
    (sys.executable, '-B', 'conformance/platform/write-journey/parity.py'), WRITE_RECOVERY_INPUTS)


SUITES[('write-recovery', 'e2e')] = Suite('write-recovery', 'local-host-e2e', 'local-host-e2e', WRITE_RECOVERY_CASES,
    (sys.executable, '-B', 'conformance/platform/write-journey/e2e.py'), WRITE_RECOVERY_INPUTS, requires_pg=True)


LARAVEL_PG_CASES = ('CM-041', 'CM-042', 'V2ALL-MANAGED-POSITIVE', 'V2ALL-MANAGED-NEGATIVE',
    'V2ALL-MANAGED-FAULT', 'managed.disclosure-revocation', 'managed.budget-unknown',
    'managed.delivery-unknown', 'managed.production-no-fake', 'managed.reset-failure',
    'managed.reset-all-ports', 'managed.opt-in-provider', 'managed.octane-sandbox',
    'managed.accounting-failure', 'managed.command-admission', 'managed.single-loop-replay', 'managed.evidence-tenant', 'managed.pg-session-reset')


LARAVEL_CASES = LARAVEL_PG_CASES + ('managed.composer-valid', 'managed.static-analysis',
    'managed.production-no-dev', 'managed.reuse-map')


LARAVEL_INPUTS = tuple(dict.fromkeys(WRITE_RECOVERY_INPUTS + tuple(str(p.relative_to(ROOT))
    for base in (ROOT / 'packages/agentools-laravel/src', ROOT / 'packages/agentools-laravel/tests/Composition')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml'}) + (
        'packages/agentools-laravel/composer.json', 'packages/agentools-laravel/composer.lock',
        'packages/agentools-laravel/phpstan.neon', 'packages/agentools-laravel/vendor/autoload.php',
        'packages/agentools-laravel/tests/Composition/composition.py',
        'packages/agentools-laravel/tests/Composition/ManagedTest.php',
        'packages/agentools-laravel/tests/Composition/LifecycleTest.php',
        'packages/agentools-laravel/tests/Composition/no_dev.py',
        'packages/agentools-laravel/tests/Composition/reuse-map.json', 'docs/platform/laravel.md')))


SUITES[('laravel-composition', 'pg-test')] = Suite('laravel-composition', 'isolated-postgres', 'isolated-postgres',
    LARAVEL_PG_CASES, (sys.executable, '-B', 'packages/agentools-laravel/tests/Composition/run.py'),
    LARAVEL_INPUTS, requires_pg=True)


# The acceptance test command self-provisions/verifies PG through the existing safe bootstrap.
# Its nested proof is mandatory below, even though the public command has no --isolated option.
SUITES[('laravel-composition', 'test')] = Suite('laravel-composition', 'contract-scripted', 'contract-scripted',
    LARAVEL_CASES, (sys.executable, '-B', 'packages/agentools-laravel/tests/Composition/composition.py'), LARAVEL_INPUTS)


DEFINITIONS_PG_CASES = ('definitions.immutable-owner', 'definitions.hash-conflict', 'definitions.draft-isolation',
    'definitions.current-revocation', 'plugins.selected-data-only', 'plugins.failure-policy', 'plugins.bounds',
    'plugins.reset-failure', 'instances.cas-replay', 'instances.session-pins', 'instances.current-tenant',
    'instances.commit-fault', 'instances.schema-version', 'definitions.managed-positive',
    'definitions.managed-negative', 'definitions.fragment-guards', 'definitions.managed-fault')


DEFINITIONS_CASES = DEFINITIONS_PG_CASES + ('definitions.composer-valid', 'definitions.static-analysis',
    'definitions.production-no-dev', 'definitions.attribution')


DEFINITIONS_INPUTS = tuple(dict.fromkeys(LARAVEL_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'packages/agentools-laravel/src/Definitions', ROOT / 'packages/agentools-laravel/src/Plugins',
    ROOT / 'packages/agentools-laravel/tests/Definitions') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml', '.sql', '.md'}) + (
        'packages/agentools-laravel/tests/Definitions/composition.py',
        'packages/agentools-laravel/tests/Definitions/RegistryTest.php',
        'packages/agentools-laravel/tests/Definitions/PluginTest.php',
        'packages/agentools-laravel/tests/Definitions/InstanceTest.php',
        'packages/agentools-laravel/tests/Definitions/AdmissionTest.php',
        'packages/agentools-laravel/tests/Definitions/attribution.json',
        'packages/agentools-laravel/src/Definitions/schema.sql')))


SUITES[('platform-definitions', 'pg-test')] = Suite('platform-definitions', 'isolated-postgres', 'isolated-postgres',
    DEFINITIONS_PG_CASES, (sys.executable, '-B', 'packages/agentools-laravel/tests/Definitions/run.py'),
    DEFINITIONS_INPUTS, requires_pg=True)


SUITES[('platform-definitions', 'test')] = Suite('platform-definitions', 'contract-scripted', 'contract-scripted',
    DEFINITIONS_CASES, (sys.executable, '-B', 'packages/agentools-laravel/tests/Definitions/composition.py'), DEFINITIONS_INPUTS)


COMPOSITION_PORT_CASES = ('fake.ports-identity-state', 'fake.raw-admission-and-purpose-denial',
    'fake.delivery-disclosure-and-unknown', 'fake.owner-requires-durable-boundary',
    'fake.external-fault-and-lookup', 'fake.stream-terminal-loss-stays-unknown', 'fake.tenant-cache-reset')


COMPOSITION_TESTING_PG_CASES = ('V2ALL-FAKE-POSITIVE', 'V2ALL-FAKE-NEGATIVE', 'V2ALL-FAKE-FAULT',
    'fake-profile.raw-admission', 'fake-profile.worker-isolation', 'fake-profile.after-commit',
    'fake-profile.model-recovery', 'fake-profile.owner-boundary')


COMPOSITION_TESTING_CASES = COMPOSITION_PORT_CASES + COMPOSITION_TESTING_PG_CASES + (
    'fake-profile.composer-valid', 'fake-profile.static-analysis',
    'fake-profile.consumer-analysis', 'fake-profile.production-no-dev')


COMPOSITION_TESTING_INPUTS = tuple(dict.fromkeys(DEFINITIONS_INPUTS + tuple(str(p.relative_to(ROOT))
    for base in (ROOT / TESTING / 'src/Composition', ROOT / TESTING / 'tests/Composition',
        ROOT / 'packages/agentools-laravel/tests/Testing', ROOT / 'fixtures/platform/v1/composition')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml', '.md'}) + (
        f'{TESTING}/composer.json', f'{TESTING}/composer.lock', f'{TESTING}/phpstan.neon',
        f'{TESTING}/src/Models/PreciseClock.php', f'{TESTING}/src/Failpoints.php', f'{TESTING}/src/FaultPoint.php',
        f'{TESTING}/src/ScriptedDisclosure.php', f'{TESTING}/vendor/autoload.php',
        'packages/agentools-laravel/tests/Testing/composition.py',
        'packages/agentools-laravel/tests/Testing/ProfileTest.php',
        'packages/agentools-laravel/tests/Testing/FaultTest.php',
        f'{TESTING}/tests/Composition/ports.php', 'fixtures/platform/v1/composition/testing-profile.json')))


SUITES[('composition-testing', 'pg-test')] = Suite('composition-testing', 'isolated-postgres', 'isolated-postgres',
    COMPOSITION_TESTING_PG_CASES, (sys.executable, '-B', 'packages/agentools-laravel/tests/Testing/run.py'),
    COMPOSITION_TESTING_INPUTS, requires_pg=True)


SUITES[('composition-testing', 'test')] = Suite('composition-testing', 'contract-scripted', 'contract-scripted',
    COMPOSITION_TESTING_CASES, (sys.executable, '-B', 'packages/agentools-laravel/tests/Testing/composition.py'),
    COMPOSITION_TESTING_INPUTS)


FILAMENT_PG_CASES = ('V2ALL-ADMIN-POSITIVE', 'V2ALL-ADMIN-NEGATIVE', 'V2ALL-ADMIN-FAULT',
    'admin.audit-fail-closed', 'admin.diagnostics-permission-ttl', 'admin.worker-tenant-switch',
    'admin.production-no-fake', 'admin.page-fresh-redacted', 'admin.cleanup-partial-failure', 'admin.unknown-owner-outcome')


FILAMENT_SHELL_CASES = ('admin.route-opt-in', 'admin.view-escaping')


FILAMENT_CASES = FILAMENT_PG_CASES + FILAMENT_SHELL_CASES + (
    'admin.composer-valid', 'admin.static-analysis', 'admin.production-no-dev')


FILAMENT_INPUTS = tuple(dict.fromkeys(LARAVEL_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'extensions/filament/src', ROOT / 'extensions/filament/resources', ROOT / 'extensions/filament/tests')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml'}) + (
        'extensions/filament/composer.json', 'extensions/filament/composer.lock',
        'extensions/filament/phpstan.neon', 'extensions/filament/vendor/autoload.php',
        'extensions/filament/tests/InspectorTest.php', 'extensions/filament/tests/ShellTest.php',
        'extensions/filament/tests/cases.json', 'extensions/filament/tests/run.py',
        'extensions/filament/tests/shell.py', 'extensions/filament/tests/no_dev.py',
        'extensions/filament/tests/no-dev.php', 'extensions/filament/tests/suite.py',
        'extensions/filament/resources/views/inspect.blade.php',
        'extensions/filament/resources/views/projection.blade.php', 'docs/platform/admin.md')))


SUITES[('filament', 'pg-test')] = Suite('filament', 'isolated-postgres', 'isolated-postgres',
    FILAMENT_PG_CASES, (sys.executable, '-B', 'extensions/filament/tests/run.py'), FILAMENT_INPUTS, requires_pg=True)


SUITES[('filament', 'test')] = Suite('filament', 'contract-scripted', 'contract-scripted', FILAMENT_CASES,
    (sys.executable, '-B', 'extensions/filament/tests/suite.py'), FILAMENT_INPUTS)


SCHEDULER_PG_CASES = ('CM-045', 'CM-046', 'CM-047', 'V2ALL-SCHED-NEGATIVE',
    'scheduler.atomic-rollback', 'scheduler.stop-unplanned-denied', 'scheduler.crash-after-commit',
    'V2ALL-SCHED-POSITIVE', 'CM-048', 'scheduler.common-guards-source-binding', 'V2ALL-SCHED-FAULT',
    'scheduler.tenant-production', 'scheduler.guard-required-alias-denied')


SCHEDULER_CALENDAR_CASES = ('scheduler.dst-overlap-zone', 'scheduler.dst-gap',
    'scheduler.misfire-policies', 'scheduler.explicit-policies')


SCHEDULER_CASES = SCHEDULER_PG_CASES + SCHEDULER_CALENDAR_CASES + (
    'scheduler.composer-valid', 'scheduler.static-analysis', 'scheduler.core-port-analysis', 'scheduler.production-no-dev')


SCHEDULER_INPUTS = tuple(dict.fromkeys(LARAVEL_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'extensions/scheduler/src', ROOT / 'extensions/scheduler/tests', ROOT / 'fixtures/platform/v1/scheduler')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.xml', '.sql'}) + (
        'extensions/scheduler/composer.json', 'extensions/scheduler/composer.lock', 'extensions/scheduler/phpstan.neon',
        'extensions/scheduler/.gitignore', 'extensions/scheduler/vendor/autoload.php',
        'extensions/scheduler/tests/StoreTest.php', 'extensions/scheduler/tests/RuntimeTest.php',
        'extensions/scheduler/tests/CalendarTest.php', 'extensions/scheduler/tests/worker.php',
        'extensions/scheduler/tests/Evidence.php', 'extensions/scheduler/tests/run.py',
        'extensions/scheduler/tests/calendar.py', 'extensions/scheduler/tests/no_dev.py',
        'extensions/scheduler/tests/no-dev.php', 'extensions/scheduler/tests/suite.py',
        'extensions/scheduler/src/schema.sql', 'packages/agentools-core/src/Scheduling/SchedulePort.php',
        'fixtures/platform/v1/scheduler/cases.json', 'docs/platform/scheduler.md')))


SUITES[('scheduler', 'pg-test')] = Suite('scheduler', 'isolated-postgres', 'isolated-postgres',
    SCHEDULER_PG_CASES, (sys.executable, '-B', 'extensions/scheduler/tests/run.py'), SCHEDULER_INPUTS, requires_pg=True)


SUITES[('scheduler', 'test')] = Suite('scheduler', 'contract-scripted', 'contract-scripted', SCHEDULER_CASES,
    (sys.executable, '-B', 'extensions/scheduler/tests/suite.py'), SCHEDULER_INPUTS)


PROFILE_UNIT_CASES = ('profiles.typed-owner-registry', 'profiles.content-hash-codec',
    'profiles.compiler-output-pin', 'profiles.dependency-hash-provenance', 'profiles.cross-tenant-overlay',
    'profiles.closure-duplicate-missing', 'profiles.deterministic-immutable-bytes',
    'profiles.revoked-dependency-not-cached', 'profiles.strict-manifest-envelope')


PROFILE_EXAMPLE_CASES = ('profiles.generated-manifest-examples',)


PROFILE_CASES = PROFILE_UNIT_CASES + PROFILE_EXAMPLE_CASES + ('profiles.core-composer-valid',
    'profiles.pg-composer-valid', 'profiles.core-static-analysis', 'profiles.pg-static-analysis', 'profiles.production-no-dev')


PROFILE_PG_CASES = ('profiles.published-immutable', 'profiles.validation-failure-draft',
    'profiles.publish-current-dependencies', 'profiles.publication-identity-cas', 'profiles.lifecycle-history',
    'profiles.tenant-current-owner', 'profiles.schema-version', 'profiles.assignment-new-sessions-only',
    'profiles.assignment-command-cas', 'profiles.current-guards-over-pins', 'profiles.explicit-migration-audit',
    'profiles.migration-denial', 'profiles.concurrent-publish', 'profiles.concurrent-pin',
    'profiles.publish-sigkill-recovery', 'profiles.pin-sigkill-recovery', 'profiles.migration-sigkill-recovery',
    'profiles.migration-commit-rollback')


PROFILE_INPUTS = tuple(dict.fromkeys(tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Profiles', ROOT / CORE / 'src/Common', ROOT / CORE / 'src/Security',
    ROOT / CORE / 'tests/Profiles', ROOT / 'packages/agentools-postgres/src/Profiles',
    ROOT / 'packages/agentools-postgres/tests/Profiles', ROOT / 'fixtures/platform/v1/profiles')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.sql', '.xml', '.md'}) + (
        f'{CORE}/composer.json', f'{CORE}/composer.lock', f'{CORE}/phpstan.neon',
        f'{CORE}/tests/Common/JcsAdapter.php', f'{CORE}/tests/Common/TestHost.php',
        f'{CORE}/tests/Common/Harness.php', f'{CORE}/tests/Common/bootstrap.php',
        'packages/agentools-postgres/composer.json', 'packages/agentools-postgres/composer.lock',
        'packages/agentools-postgres/phpstan.neon', 'packages/agentools-postgres/tests/run.py',
        'packages/agentools-postgres/tests/IsolatedDatabase.php',
        'packages/agentools-postgres/tests/Runtime/TestRevisions.php',
        'packages/agentools-postgres/src/Runtime/Connection.php',
        'packages/agentools-postgres/src/Runtime/RepositoryContext.php',
        'packages/agentools-postgres/src/Runtime/ContextRevision.php',
        'packages/agentools-postgres/src/Runtime/StorageFailure.php',
        f'{CORE}/tests/Profiles/suite.py', f'{CORE}/tests/Profiles/publication.php',
        f'{CORE}/tests/Profiles/examples.php', f'{CORE}/tests/Profiles/no_dev.py',
        'packages/agentools-postgres/src/Profiles/schema.sql',
        'packages/agentools-postgres/tests/Profiles/run.py',
        'packages/agentools-postgres/tests/Profiles/PublicationTest.php',
        'packages/agentools-postgres/tests/Profiles/PinningTest.php',
        'packages/agentools-postgres/tests/Profiles/RecoveryTest.php',
        'packages/agentools-postgres/tests/Profiles/worker.php',
        'fixtures/platform/v1/profiles/bundle-7.json', 'fixtures/platform/v1/profiles/bundle-8.json',
        'fixtures/platform/v1/profiles/skill-dependency.json', 'fixtures/platform/v1/profiles/paired-merge.json',
        'fixtures/platform/v1/profiles/skill-manifest.example.json',
        'fixtures/platform/v1/profiles/README.md', 'tools/storage_chaos.py',
        'php/composer.json', 'php/composer.lock', 'php/src/Schema/Canonicalizer.php',
        'tools/platform_gate.py', 'tools/tests/test_platform_gate.py')))


SUITES[('profile-publish', 'test')] = Suite('profile-publish', 'contract-scripted', 'contract-scripted',
    PROFILE_CASES, (sys.executable, '-B', f'{CORE}/tests/Profiles/suite.py'), PROFILE_INPUTS)


SUITES[('profile-publish', 'pg-test')] = Suite('profile-publish', 'isolated-postgres', 'isolated-postgres',
    PROFILE_PG_CASES, (sys.executable, '-B', 'packages/agentools-postgres/tests/Profiles/run.py'),
    PROFILE_INPUTS, requires_pg=True)


PROFILE_MERGE_CORE_CASES = ('CM-001','CM-002','V2ALL-PROFILE-POSITIVE','V2ALL-PROFILE-NEGATIVE',
    'merge.methodology-approved','merge.style-bounds','merge.required-capability',
    'merge.deterministic-provenance','merge.document-hash-validation','merge.dependency-closure')


PROFILE_MERGE_LIVE_CASES = ('CM-004','V2ALL-PROFILE-FAULT','merge.material-rights-current',
    'merge.no-unknown-default','merge.operational-role-required','merge.filtered-serialization')


PROFILE_MERGE_PG_CASES = ('CM-003','CM-005','CM-006','V2-P7-2-TENANT-POS','V2-P7-2-TENANT-FAULT')


PROFILE_MERGE_CASES = PROFILE_MERGE_CORE_CASES + PROFILE_MERGE_LIVE_CASES + PROFILE_MERGE_PG_CASES + (
    'merge.composer-valid','merge.static-analysis','merge.production-no-dev')


PROFILE_MERGE_INPUTS = tuple(dict.fromkeys(PROFILE_INPUTS + tuple(str(p.relative_to(ROOT))
    for p in sorted((ROOT / 'fixtures/platform/v1/merge').rglob('*')) if p.is_file()) + (
        f'{CORE}/tests/Profiles/merge.php', f'{CORE}/tests/Profiles/merge-live.php',
        f'{CORE}/tests/Profiles/merge-pg.py', f'{CORE}/tests/Profiles/merge-suite.py',
        f'{CORE}/tests/Profiles/merge-phpunit.xml', f'{CORE}/tests/Profiles/merge-pg-bootstrap.php',
        f'{CORE}/tests/Profiles/MergeFixture.php', f'{CORE}/tests/Profiles/MergeProof.php',
        f'{CORE}/tests/Profiles/PublicationMergeTest.php',
        f'{CORE}/src/Profiles/Composition/Composer.php', f'{CORE}/src/Profiles/Composition/TypedCompiler.php',
        'fixtures/platform/v1/merge/compatible.json', 'fixtures/platform/v1/merge/conflict.json',
        'fixtures/platform/v1/merge/README.md')))


SUITES[('profile-merge','test')] = Suite('profile-merge','contract-scripted','contract-scripted',
    PROFILE_MERGE_CASES, (sys.executable,'-B',f'{CORE}/tests/Profiles/merge-suite.py'), PROFILE_MERGE_INPUTS)


SKILL_CORE_CASES = ('CM-007','CM-008','V2ALL-SKILL-POSITIVE','V2ALL-SKILL-NEGATIVE',
    'skills.missing-context','skills.reproducible-host-route','skills.tool-versions-availability',
    'skills.token-bounds','skills.permissions-shortlist','skills.metadata-bounds')


SKILL_LIFECYCLE_CASES = ('V2ALL-SKILL-FAULT','skills.injection-remains-data','skills.qualification-exact-tuple',
    'skills.publication-qualification-required','skills.versioned-new-runs','skills.tenant-code-separation','skills.current-guard-after-load')


SKILL_EXAMPLE_CASES = ('skills.generated-examples',)


SKILL_CASES = SKILL_CORE_CASES + SKILL_LIFECYCLE_CASES + SKILL_EXAMPLE_CASES + (
    'skills.composer-valid','skills.static-analysis','skills.production-no-dev')


SKILL_INPUTS = tuple(dict.fromkeys(PROFILE_MERGE_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Models', ROOT / CORE / 'src/Context', ROOT / 'fixtures/platform/v1/skills')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.json','.md'}) + (
        f'{CORE}/src/Profiles/Skills/SkillManifest.php', f'{CORE}/src/Profiles/Skills/Router.php',
        f'{CORE}/src/Profiles/Skills/ManifestCodec.php', f'{CORE}/src/Profiles/Skills/Projection.php',
        f'{CORE}/tests/Profiles/Skills/contract.php', f'{CORE}/tests/Profiles/Skills/lifecycle.php',
        f'{CORE}/tests/Profiles/Skills/examples.php', f'{CORE}/tests/Profiles/Skills/suite.py',
        f'{CORE}/tests/Profiles/Skills/no_dev.py', f'{CORE}/tests/Profiles/Skills/Fixture.php',
        f'{CORE}/tests/Profiles/Skills/Capture.php', f'{CORE}/tests/Profiles/Skills/Proof.php',
        'fixtures/platform/v1/skills/manifest.json', 'fixtures/platform/v1/skills/fragment.json',
        'fixtures/platform/v1/skills/selection.json', 'fixtures/platform/v1/skills/README.md')))


SUITES[('skill-selection','test')] = Suite('skill-selection','contract-scripted','contract-scripted',
    SKILL_CASES,(sys.executable,'-B',f'{CORE}/tests/Profiles/Skills/suite.py'),SKILL_INPUTS)


CONTEXT_CORE_CASES = ('CM-009','CM-010','CM-011','CM-012','CM-013','V2-P7-4-TRUST-POS','V2-P7-4-TOKENIZER-FAULT')


CONTEXT_LIFECYCLE_CASES = ('V2ALL-CONTEXT-POSITIVE','V2ALL-CONTEXT-NEGATIVE','V2ALL-CONTEXT-FAULT',
    'V2ALL-TOKEN-POSITIVE','V2ALL-TOKEN-NEGATIVE','V2ALL-TOKEN-FAULT','context.diagnostics-authorized-ttl')


CONTEXT_EXAMPLE_CASES = ('context.generated-examples',)


CONTEXT_PG_CASES = ('context.snapshot-durable-replay','context.snapshot-current-scope','context.snapshot-integrity-conflict')


CONTEXT_CASES = CONTEXT_CORE_CASES + CONTEXT_LIFECYCLE_CASES + CONTEXT_EXAMPLE_CASES + CONTEXT_READ_CASES + CONTEXT_PG_CASES + (
    'context.composer-valid','context.static-analysis','context.production-no-dev')


CONTEXT_INPUTS = tuple(dict.fromkeys(tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Common', ROOT / CORE / 'src/Security', ROOT / CORE / 'src/Context', ROOT / CORE / 'tests/Context',
    ROOT / POSTGRES / 'src/Context', ROOT / POSTGRES / 'tests/Context', ROOT / 'spec/platform/v1/context', ROOT / 'fixtures/platform/v1/context')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.json','.sql','.md'}) + (
    f'{CORE}/composer.json',f'{CORE}/composer.lock',f'{CORE}/phpstan.neon', f'{CORE}/src/Profiles/BundleRef.php',
    f'{CORE}/tests/Common/bootstrap.php',f'{CORE}/tests/Common/Harness.php',f'{CORE}/tests/Common/JcsAdapter.php',f'{CORE}/tests/Common/TestHost.php',
    f'{POSTGRES}/composer.json',f'{POSTGRES}/composer.lock',f'{POSTGRES}/src/Runtime/Connection.php',f'{POSTGRES}/src/Runtime/RepositoryContext.php',
    f'{POSTGRES}/src/Runtime/ContextRevision.php',f'{POSTGRES}/src/Runtime/StorageFailure.php',f'{POSTGRES}/tests/IsolatedDatabase.php',
    'php/src/Schema/Canonicalizer.php','tools/platform_gate.py','tools/tests/test_platform_gate.py')))


SUITES[('context-compiler','test')] = Suite('context-compiler','contract-scripted','contract-scripted',CONTEXT_CASES,
    (sys.executable,'-B',f'{CORE}/tests/Context/suite.py'),CONTEXT_INPUTS)


SUITES[('context-compiler','pg-test')] = Suite('context-compiler-pg','isolated-postgres','isolated-postgres',CONTEXT_PG_CASES,
    ('php',f'{POSTGRES}/tests/Context/snapshots.php'),CONTEXT_INPUTS,requires_pg=True)


HISTORY_CORE_CASES = ('CM-014','CM-017','V2ALL-HISTORY-POSITIVE','V2ALL-HISTORY-NEGATIVE','V2ALL-HISTORY-FAULT',
    'history.working-cas','history.trigger-source-rebuild','history.bounded-unavailable')


MEMORY_CORE_CASES = ('CM-015','CM-016','memory.lifecycle-evidence-dedup','memory.expiry-revoke','memory.consent-export','memory.tenant-injection')


HISTORY_EXAMPLE_CASES = ('history.generated-owner-example',)


HISTORY_CASES = HISTORY_CORE_CASES + MEMORY_CORE_CASES + HISTORY_EXAMPLE_CASES + (
    'history.composer-valid','history.static-analysis','history.production-no-dev')


SUMMARY_DURABLE_CASES = ('summary.durable-metadata','summary.monotone-integrity','summary.source-cascade','summary.current-guards-corruption')


SUMMARY_CONCURRENT_CASES = ('summary.competing-connections',)


SUMMARY_RECOVERY_CASES = ('summary.crash-restart',)


SUMMARY_PG_CASES = SUMMARY_DURABLE_CASES + SUMMARY_CONCURRENT_CASES + SUMMARY_RECOVERY_CASES


HISTORY_INPUTS = tuple(dict.fromkeys(CONTEXT_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / POSTGRES / 'src/Summaries', ROOT / POSTGRES / 'tests/Summaries', ROOT / 'fixtures/platform/v1/history')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.json','.sql','.md'})))


SUITES[('history-memory','test')] = Suite('history-memory','contract-scripted','contract-scripted',HISTORY_CASES,
    (sys.executable,'-B',f'{CORE}/tests/Context/History/suite.py'),HISTORY_INPUTS)


SUITES[('history-memory','pg-test')] = Suite('history-memory-pg','isolated-postgres','isolated-postgres',SUMMARY_PG_CASES,
    (sys.executable,'-B',f'{POSTGRES}/tests/Summaries/suite.py'),HISTORY_INPUTS,requires_pg=True)


SECURITY_GUARD_CASES = ('security.injection-surfaces','security.stale-revision','security.current-source-revoke','security.entry-parity',
    'security.exact-rendered-binding','security.emergency-and-unknown','security.snapshot-integrity-and-scope')


SECURITY_DISCLOSURE_CASES = ('CM-043','security.disclosure-denial-and-revoke','security.checked-segments-interruption','security.live-approved',
    'security.unknown-delivery','security.output-order-bounds','security.disclosure-policy-refresh')


SECURITY_WORKER_CASES = ('security.worker-isolation','security.worker-reset-fault','security.redacted-logs-diagnostics')


SECURITY_EXAMPLE_CASES = ('security.generated-examples',)


SECURITY_CASES = SECURITY_GUARD_CASES + SECURITY_DISCLOSURE_CASES + SECURITY_WORKER_CASES + SECURITY_EXAMPLE_CASES + (
    'security.composer-valid','security.static-analysis','security.production-no-dev')


SECURITY_INPUTS = tuple(dict.fromkeys(HISTORY_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'tests/Security', ROOT / CORE / 'src/Models', ROOT / 'fixtures/platform/v1/security') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php','.py','.json','.md'}) + (
        f'{CORE}/src/Runtime/RequestRenderer.php', f'{CORE}/src/Runtime/GuardedTransport.php',
        f'{CORE}/src/Models/ModelTransport.php', f'{CORE}/src/Models/ModelRequest.php', f'{CORE}/src/Models/TransportPreflight.php',
        f'{CORE}/src/Profiles/DefinitionRef.php')))


SUITES[('context-guards','test')] = Suite('context-guards','contract-scripted','contract-scripted',SECURITY_CASES,
    (sys.executable,'-B',f'{CORE}/tests/Security/suite.py'),SECURITY_INPUTS)


SUITES[('context-security','test')] = SUITES[('context-guards','test')]


PROFILE_ADMIN_PG_CASES = ('profile-admin.lifecycle', 'profile-admin.immutable',
    'profile-admin.conflict-provenance', 'profile-admin.cross-tenant-actor', 'profile-admin.current-revocation',
    'profile-admin.assignment-pins-migration', 'profile-admin.command-cas', 'profile-admin.emergency-compatibility',
    'profile-admin.deprecate-retire', 'profile-admin.audit-unknown', 'profile-admin.scope-production',
    'profile-admin.page-current-rights', 'profile-admin.untrusted-form', 'profile-admin.host-bindings')


PROFILE_ADMIN_SHELL_CASES = ('profile-admin.route-opt-in', 'profile-admin.escaped-conflict')


PROFILE_ADMIN_CASES = PROFILE_ADMIN_PG_CASES + PROFILE_ADMIN_SHELL_CASES + (
    'profile-admin.composer-valid', 'profile-admin.static-analysis', 'profile-admin.production-no-dev')


PROFILE_ADMIN_INPUTS = tuple(dict.fromkeys(FILAMENT_INPUTS + PROFILE_INPUTS + PROFILE_MERGE_INPUTS + (
    'extensions/filament/tests/ProfilePublishTest.php', 'extensions/filament/tests/ProfileShellTest.php',
    'extensions/filament/tests/Usage/ProfileUsageTest.php',
    'extensions/filament/tests/ProfileFixture.php', 'extensions/filament/tests/profile-publish.xml',
    'extensions/filament/tests/profile-shell.xml', 'extensions/filament/tests/profile-cases.json',
    'extensions/filament/tests/profile-run.py', 'extensions/filament/tests/profile-shell.py',
    'extensions/filament/tests/profile-suite.py', 'extensions/filament/src/Profiles/Admin.php',
    'extensions/filament/src/Pages/Profiles.php', 'extensions/filament/resources/views/profiles.blade.php',
    'extensions/filament/resources/views/profile-projection.blade.php', 'extensions/filament/README.md',
    'tools/platform_gate.py', 'tools/tests/test_platform_gate.py')))


SUITES[('profile-publish-admin', 'pg-test')] = Suite('profile-publish-admin-pg', 'isolated-postgres', 'isolated-postgres',
    PROFILE_ADMIN_PG_CASES, (sys.executable, '-B', 'extensions/filament/tests/profile-run.py'), PROFILE_ADMIN_INPUTS, requires_pg=True)


SUITES[('profile-publish-admin', 'test')] = Suite('profile-publish-admin', 'contract-scripted', 'contract-scripted',
    PROFILE_ADMIN_CASES, (sys.executable, '-B', 'extensions/filament/tests/profile-suite.py'), PROFILE_ADMIN_INPUTS)


# knowledge-ingest optional owner-referenced ingest; no fake durable substitute.
KNOWLEDGE_UNIT_CASES = ('knowledge.owner-projection-and-provenance', 'knowledge.tenant-audience-scope-before-source', 'knowledge.owner-denied-and-unknown', 'knowledge.source-ref-and-hash-mismatch', 'knowledge.artifact-hashes-and-source-mapping', 'knowledge.utf8-and-coordinate-boundaries', 'knowledge.hierarchy-and-duplicate-ids', 'knowledge.completeness-and-required-cards', 'knowledge.unknown-validation-cannot-publish', 'knowledge.revoke-during-extraction', 'knowledge.immutable-and-corrupt-release', 'knowledge.embedding-space-isolation', 'knowledge.multiple-pages-and-tenant-identity', 'knowledge.shared-fixtures')


KNOWLEDGE_PG_CASES = ('knowledge.durable-replay-and-hash-conflict', 'knowledge.correction-invalidates-exact-dependents', 'knowledge.failed-correction-rolls-back', 'knowledge.tenant-current-rights-and-unknown', 'knowledge.sql-immutability-and-tenant-foreign-key', 'knowledge.competing-connections', 'knowledge.crash-before-and-after-commit-restart')


KNOWLEDGE_CASES = KNOWLEDGE_UNIT_CASES + (
    'knowledge.composer-valid', 'knowledge.static-analysis', 'knowledge.production-no-dev')


KNOWLEDGE_INPUTS = tuple(dict.fromkeys(tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'extensions/knowledge/src', ROOT / 'extensions/knowledge/tests',
    ROOT / 'spec/platform/v1/knowledge', ROOT / 'fixtures/platform/v1/knowledge')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.json','.xml','.sql','.md'}) + (
    'extensions/knowledge/composer.json', 'extensions/knowledge/composer.lock',
    'extensions/knowledge/phpstan.neon', 'extensions/knowledge/.gitignore',
    'extensions/knowledge/vendor/autoload.php', 'extensions/knowledge/vendor/bin/phpunit',
    'extensions/knowledge/vendor/bin/phpstan', 'packages/agentools-postgres/tests/run.py',
    'packages/agentools-postgres/tests/IsolatedDatabase.php', 'packages/agentools-postgres/vendor/autoload.php',
    'packages/agentools-postgres/vendor/bin/phpunit', 'packages/agentools-postgres/composer.lock',
    'tools/storage_chaos.py', 'tools/platform_gate.py', 'tools/tests/test_platform_gate.py')))


SUITES[('knowledge-ingest', 'test')] = Suite('knowledge-ingest', 'contract-scripted', 'contract-scripted',
    KNOWLEDGE_CASES, (sys.executable, '-B', 'extensions/knowledge/tests/suite.py'), KNOWLEDGE_INPUTS)


SUITES[('knowledge-ingest', 'pg-test')] = Suite('knowledge-ingest-pg', 'isolated-postgres', 'isolated-postgres',
    KNOWLEDGE_PG_CASES, (sys.executable, '-B', 'extensions/knowledge/tests/pg.py'), KNOWLEDGE_INPUTS, requires_pg=True)


# knowledge-retrieval: actual optional retrieval adapters, with scripted external owners only.
KNOWLEDGE_RETRIEVAL_UNIT_CASES = (
    'CM-018', 'CM-019', 'CM-021', 'CM-022', 'retrieval.pre-filter-metadata-and-rights',
    'retrieval.unknown-missing-expiry', 'retrieval.run-and-cache-binding', 'CM-020',
    'V2-P8-2-SPACE-POS', 'V2-P8-2-SPACE-FAULT', 'V2-P8-2-RETRIEVAL-POS',
    'V2ALL-KNOWLEDGE-POSITIVE', 'V2ALL-KNOWLEDGE-NEGATIVE', 'V2ALL-KNOWLEDGE-FAULT',
    'retrieval.rank-fusion-and-rerank', 'retrieval.overlap-dedup-diversity',
    'retrieval.utf8-minimal-budgets', 'retrieval.invalid-vectors', 'retrieval.cache-and-rerank-poison',
    'retrieval.last-boundary-worker-reset', 'retrieval.shared-fixtures-owner-views',
    'retrieval.query-selection-limits', 'retrieval.cache-shape-and-lifetime',
    'retrieval.source-change-at-final-repository-read',
)


KNOWLEDGE_RETRIEVAL_CASES = KNOWLEDGE_RETRIEVAL_UNIT_CASES + (
    'retrieval.composer-valid', 'retrieval.static-analysis', 'retrieval.production-no-dev')


KNOWLEDGE_RETRIEVAL_INPUTS = tuple(dict.fromkeys(tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'extensions/knowledge/src', ROOT / 'extensions/knowledge/tests/Retrieval',
    ROOT / 'spec/platform/v1/knowledge', ROOT / 'fixtures/platform/v1/retrieval')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.json','.xml','.sql','.md'}) + (
    'extensions/knowledge/composer.json', 'extensions/knowledge/composer.lock',
    'extensions/knowledge/phpstan.neon', 'extensions/knowledge/.gitignore',
    'extensions/knowledge/tests/bootstrap.php', 'extensions/knowledge/tests/Fixture.php',
    'extensions/knowledge/vendor/autoload.php', 'extensions/knowledge/vendor/bin/phpunit',
    'extensions/knowledge/vendor/bin/phpstan', 'tools/platform_gate.py', 'tools/tests/test_platform_gate.py')))


SUITES[('knowledge-retrieval', 'test')] = Suite('knowledge-retrieval', 'contract-scripted', 'contract-scripted',
    KNOWLEDGE_RETRIEVAL_CASES, (sys.executable, '-B', 'extensions/knowledge/tests/Retrieval/suite.py'),
    KNOWLEDGE_RETRIEVAL_INPUTS)


# knowledge-invalidation: transitive technical dependency graph, local denial before provider deletion.
KNOWLEDGE_INVALIDATION_UNIT_CASES = ('invalidation.exact-tenant-version-hash', 'invalidation.explicit-delete-capability', 'invalidation.delete-replay-and-unknown', 'invalidation.delete-unsupported-retry', 'invalidation.cached-context-fresh-guards', 'invalidation.summary-view-revoke-and-missing', 'invalidation.memory-view-revoke')


KNOWLEDGE_INVALIDATION_PG_CASES = ('invalidation.graph-correction-and-history', 'invalidation.message-delete-revoke-consent', 'invalidation.graph-identity-tenant-and-sql', 'invalidation.durable-delete-receipts', 'invalidation.repository-stale-cache-and-history', 'invalidation.correction-atomic-rollback', 'invalidation.competing-register-revoke', 'invalidation.sigkill-invalidation-restart', 'invalidation.sigkill-provider-response-unknown', 'invalidation.explicit-correction-and-delete-reasons')


KNOWLEDGE_INVALIDATION_CASES = KNOWLEDGE_INVALIDATION_UNIT_CASES + (
    'invalidation.composer-valid', 'invalidation.static-analysis', 'invalidation.core-static-analysis', 'invalidation.production-no-dev')


KNOWLEDGE_INVALIDATION_INPUTS = tuple(dict.fromkeys(KNOWLEDGE_RETRIEVAL_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'extensions/knowledge/tests/Invalidation', ROOT / CORE / 'src', ROOT / CORE / 'tests/Context', ROOT / CORE / 'tests/Common')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.json','.xml','.md'}) + (
    f'{CORE}/composer.json', f'{CORE}/composer.lock', f'{CORE}/phpstan.neon', f'{CORE}/vendor/autoload.php', f'{CORE}/vendor/bin/phpstan',
    'extensions/knowledge/tests/bootstrap.php', 'extensions/knowledge/tests/Fixture.php',
    'packages/agentools-postgres/tests/run.py', 'packages/agentools-postgres/tests/IsolatedDatabase.php',
    'packages/agentools-postgres/vendor/autoload.php', 'packages/agentools-postgres/vendor/bin/phpunit',
    'tools/storage_chaos.py', 'php/vendor/autoload.php', 'php/src/Schema/Canonicalizer.php')))


SUITES[('knowledge-invalidation','test')] = Suite('knowledge-invalidation','contract-scripted','contract-scripted',KNOWLEDGE_INVALIDATION_CASES,
    (sys.executable,'-B','extensions/knowledge/tests/Invalidation/suite.py'),KNOWLEDGE_INVALIDATION_INPUTS)


SUITES[('knowledge-invalidation','pg-test')] = Suite('knowledge-invalidation-pg','isolated-postgres','isolated-postgres',KNOWLEDGE_INVALIDATION_PG_CASES,
    (sys.executable,'-B','extensions/knowledge/tests/Invalidation/pg.py'),KNOWLEDGE_INVALIDATION_INPUTS,requires_pg=True)


KNOWLEDGE_JOURNEY_UNIT_CASES = ('knowledge-golden.host-formula-unit-gold', 'knowledge-golden.domain-gold-insufficient', 'knowledge-golden.technical-coordinates-hashes', 'knowledge-golden.synthetic-nonpersonal-only', 'knowledge-golden.static-analysis')


KNOWLEDGE_JOURNEY_CASES = ('KNOWLEDGE-SUPPORT-GOLDEN', 'KNOWLEDGE-EDUCATION-GOLDEN', 'knowledge-golden.domain-release-gate', 'KNOWLEDGE-CORRECTION-GOLDEN', 'knowledge-golden.buffered-revoke', 'knowledge-golden.tenant-audience-unknown', 'knowledge-golden.no-fabricated-source', 'knowledge-golden.mandatory-context-budget', 'knowledge-golden.correction-before-provider', 'knowledge-golden.provider-crash-recovery', 'knowledge-golden.runnable-example', 'knowledge-golden.index-identity-and-tenant', 'KNOWLEDGE-EDUCATION-CORRECTION')


KNOWLEDGE_JOURNEY_INPUTS = tuple(dict.fromkeys(READ_JOURNEY_INPUTS + KNOWLEDGE_INVALIDATION_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'examples/platform/knowledge', ROOT / 'conformance/platform/knowledge', ROOT / 'extensions/knowledge/tests/Golden')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.json','.xml','.sql','.md','.neon'})))


SUITES[('knowledge-journey','e2e')] = Suite('knowledge-journey','local-host-e2e','local-host-e2e',KNOWLEDGE_JOURNEY_CASES,
    (sys.executable,'-B','conformance/platform/knowledge/run.py'),KNOWLEDGE_JOURNEY_INPUTS,requires_pg=True)


ROUTING_CASES = (
    'catalog.schema-validation', 'catalog.full-hash-and-evidence', 'catalog.price-unverified-not-ranked',
    'CM-023', 'V2ALL-MODEL-POSITIVE', 'routing.qualification-exact-tuple',
    'routing.qualification-expiry-and-rejection', 'routing.qualification-current-rejection',
    'routing.admin-separate-health', 'routing.legal-data-host-quota', 'routing.emergency-target-matrix',
    'routing.all-unavailable-and-tenant', 'routing.current-check-before-io',
    'routing.draining-existing-and-incident', 'routing.stream-current-and-capability', 'V2ALL-MODEL-NEGATIVE',
    'CM-024', 'CM-025', 'CM-026', 'CM-027', 'V2-P9-1-INTERRUPT-POS',
    'fallback.segment-policy-denied', 'fallback.disclosure-unknown-effect',
    'V2-P9-1-RECONCILE-POS', 'V2ALL-MODEL-FAULT',
)


ROUTING_PG_CASES = tuple('routing-pg.' + name for name in (
    'testImmutableReplayAndConflict', 'testQualificationAndLiveEmergency', 'testStateCasAndAuthorization',
    'testTenantIsolationAndDeniedWrites', 'testTamperAndSchemaRevision', 'testTraceAndFallbackIdentity',
))


ROUTING_INPUTS = tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Common', ROOT / CORE / 'src/Models', ROOT / CORE / 'tests/Models/Routing',
    ROOT / 'fixtures/platform/v1/routing') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php', '.json', '.md'}) + (
    f'{CORE}/composer.json', f'{CORE}/composer.lock', f'{CORE}/phpstan.neon', f'{CORE}/vendor/autoload.php',
    f'{CORE}/tests/Common/bootstrap.php', f'{CORE}/tests/Common/Harness.php',
    f'{CORE}/tests/Common/JcsAdapter.php', f'{CORE}/tests/Common/TestHost.php',
    f'{CORE}/tests/Models/bootstrap.php', f'{CORE}/tests/Models/ModelFixtures.php',
    'php/src/Schema/Canonicalizer.php', 'php/composer.json', 'php/composer.lock',
    'tools/platform_gate.py', 'tools/tests/test_platform_gate.py',
)


ROUTING_PG_INPUTS = ROUTING_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / 'packages/agentools-postgres/src/Deployments', ROOT / 'packages/agentools-postgres/tests/Deployments')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.sql', '.xml'}) + (
    'packages/agentools-postgres/composer.json', 'packages/agentools-postgres/composer.lock',
    'packages/agentools-postgres/phpstan.neon',
    'packages/agentools-postgres/vendor/autoload.php', 'packages/agentools-postgres/vendor/bin/phpunit',
    'packages/agentools-postgres/tests/run.py', 'packages/agentools-postgres/tests/IsolatedDatabase.php',
    'packages/agentools-postgres/src/Runtime/Connection.php', 'packages/agentools-postgres/src/Runtime/StorageFailure.php',
    'tools/storage_chaos.py',
)


SUITES[('routing', 'test')] = Suite('deployment-routing', 'contract-scripted', 'contract-scripted', ROUTING_CASES,
    ('php', f'{CORE}/tests/Models/Routing/run.php'), ROUTING_INPUTS)


SUITES[('routing', 'pg-test')] = Suite('deployment-routing-pg', 'isolated-postgres', 'isolated-postgres', ROUTING_PG_CASES,
    (sys.executable, '-B', 'packages/agentools-postgres/tests/Deployments/run.py'), ROUTING_PG_INPUTS, requires_pg=True)


SUITES[('deployment-catalog', 'test')] = SUITES[('routing', 'test')]


SUITES[('deployment-catalog', 'pg-test')] = SUITES[('routing', 'pg-test')]


SUITES[('deployment-routing', 'test')] = SUITES[('routing', 'test')]


SUITES[('deployment-routing', 'pg-test')] = SUITES[('routing', 'pg-test')]


USAGE_CASES = (
    'CM-035', 'CM-036', 'ECO-USE-001', 'ECO-USE-005', 'ECO-USE-006', 'ECO-USE-008', 'ECO-USE-010',
    'usage.observed-zero', 'usage.absent-cached-unknown', 'usage.overlap-preserved', 'usage.outbound-unproven',
    'usage.invalid-quantities-and-overlap', 'usage.separate-adapter-mapping',
    'CM-037', 'ECO-USE-002', 'CM-038', 'ECO-USE-007', 'ECO-USE-003', 'ECO-USE-009',
    'V2-P9-2-FALLBACK-NEG', 'ECO-USE-004', 'V2-P9-2-FALLBACK-POS',
    'V2ALL-USAGE-POSITIVE', 'V2ALL-USAGE-NEGATIVE', 'V2ALL-USAGE-FAULT',
    'budget.strict-scope', 'budget.identity-conflict', 'budget.denied-unavailable-unknown',
    'budget.current-guards', 'budget.release-exposure', 'budget.unknown-settlement', 'budget.renew', 'budget.result-codec',
)


USAGE_PORTABLE_CASES = (
    'CM-035', 'CM-036', 'ECO-USE-001', 'ECO-USE-005', 'ECO-USE-006', 'ECO-USE-008', 'ECO-USE-010',
    'usage.observed-zero', 'usage.absent-cached-unknown', 'usage.overlap-preserved', 'usage.outbound-unproven',
    'ECO-USE-002', 'ECO-USE-003', 'ECO-USE-009', 'V2-P9-2-FALLBACK-NEG', 'ECO-USE-004', 'ECO-USE-007',
    'V2-P9-2-FALLBACK-POS', 'budget.result-codec',
)


USAGE_INPUTS = tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / CORE / 'src/Usage', ROOT / CORE / 'src/Budget', ROOT / CORE / 'src/Common',
    ROOT / CORE / 'tests/Usage', ROOT / 'spec/platform/v1/usage', ROOT / 'fixtures/platform/v1/usage')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.md'}) + (
    f'{CORE}/composer.json', f'{CORE}/composer.lock', f'{CORE}/phpstan.neon', f'{CORE}/vendor/autoload.php',
    f'{CORE}/tests/Common/bootstrap.php', f'{CORE}/tests/Common/JcsAdapter.php',
    f'{CORE}/tests/Common/Harness.php', f'{CORE}/tests/Common/TestHost.php',
    'php/src/Schema/Canonicalizer.php', 'php/composer.json', 'php/composer.lock',
    'tools/platform_gate.py', 'tools/tests/test_platform_gate.py',
)


USAGE_PARITY_INPUTS = USAGE_INPUTS + (
    'dart/agentools/lib/platform_usage.dart', 'dart/agentools/lib/src/platform/usage.dart',
    'dart/agentools/lib/src/schema/canonicalizer.dart', 'dart/agentools/lib/src/schema/jcs_number.dart',
    'dart/agentools/pubspec.yaml', 'dart/agentools/pubspec.lock',
    'dart/agentools/test/platform/usage_contract.dart', 'dart/agentools/test/platform/usage_worker.dart',
    'dart/agentools/test/platform/usage_test.dart',
)


SUITES[('usage-normalization', 'test')] = Suite('usage-accounting', 'contract-scripted', 'contract-scripted', USAGE_CASES,
    ('php', f'{CORE}/tests/Usage/run.php'), USAGE_INPUTS)


SUITES[('usage-budget', 'test')] = SUITES[('usage-normalization', 'test')]


SUITES[('usage', 'test')] = SUITES[('usage-normalization', 'test')]


SUITES[('usage-admission', 'test')] = SUITES[('usage-normalization', 'test')]


SUITES[('usage-parity', 'test')] = Suite('usage-accounting-parity', 'contract-scripted', 'contract-scripted', USAGE_PORTABLE_CASES,
    (sys.executable, '-B', f'{CORE}/tests/Usage/parity.py'), USAGE_PARITY_INPUTS)


USAGE_RESERVATIONS_CASES = (
    'CM-039', 'ECO-ADM-001', 'ECO-ADM-002', 'ECO-ADM-004', 'ECO-ADM-005',
    'V2ALL-ADMISSION-POSITIVE', 'V2ALL-ADMISSION-NEGATIVE', 'V2ALL-ADMISSION-FAULT',
    'accounting.explicit-owner-proof',
)


USAGE_RESERVATIONS_PG_CASES = (
    'CM-040', 'accounting.atomic-response-export', 'accounting.identity-quarantine',
    'accounting.correction-replacement', 'accounting.settle-once', 'accounting.admission-conflict-backlog',
    'accounting.denial-revocation-before-provider', 'ECO-ADM-003', 'accounting.lost-admit-ack',
    'accounting.lost-release-renew', 'accounting.no-lookup-no-retry', 'accounting.export-replay-backoff',
    'accounting.worker-reset-redaction', 'accounting.competing-connections',
    'accounting.crash-commit-windows', 'accounting.crash-export-ack',
)


USAGE_RESERVATIONS_INPUTS = tuple(dict.fromkeys(USAGE_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / POSTGRES / 'src/Usage', ROOT / POSTGRES / 'src/Budget', ROOT / POSTGRES / 'tests/Usage',
        ROOT / 'packages/agentools-laravel/src/Usage', ROOT / 'fixtures/platform/v1/admission',
        ROOT / POSTGRES / 'schema', ROOT / POSTGRES / 'tests/Models', ROOT / POSTGRES / 'tests/Runtime',
        ROOT / CORE / 'src/Runtime', ROOT / CORE / 'src/Models', ROOT / CORE / 'src/Security',
    ) for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.md', '.sql'}
) + (f'{POSTGRES}/src/Models/InvocationRepository.php', f'{POSTGRES}/src/Runtime/Connection.php',
     f'{POSTGRES}/src/Runtime/RepositoryContext.php', f'{POSTGRES}/src/Migrator.php',
     f'{POSTGRES}/tests/IsolatedDatabase.php', f'{POSTGRES}/tests/Context/bootstrap.php',
     f'{CORE}/tests/Context/Fixture.php',
     f'{POSTGRES}/composer.json', f'{POSTGRES}/composer.lock', f'{POSTGRES}/vendor/autoload.php',
     'packages/agentools-laravel/src/Managed/Composition.php', 'packages/agentools-laravel/composer.json')))


SUITES[('usage-reservations', 'test')] = Suite('usage-reservations', 'contract-scripted', 'contract-scripted', USAGE_RESERVATIONS_CASES,
    (sys.executable, '-B', f'{POSTGRES}/tests/Usage/run.py'), USAGE_RESERVATIONS_INPUTS)


SUITES[('usage-reservations', 'pg-test')] = Suite('usage-reservations-pg', 'isolated-postgres', 'isolated-postgres', USAGE_RESERVATIONS_PG_CASES,
    (sys.executable, '-B', f'{POSTGRES}/tests/Usage/run.py', '--postgres'), USAGE_RESERVATIONS_INPUTS, requires_pg=True)


CACHE_MANAGER_CASES = (
    'CM-031', 'cache.closed-key-and-kind', 'cache.personal-retention', 'CM-034', 'cache.measured-roi',
    'CM-032', 'CM-033', 'V2-P9-4-REVOKE-POS', 'V2-P9-4-MISS-POS', 'cache.hit-current-acl-budget',
    'cache.mid-use-revoke', 'V2ALL-CACHE-FAULT', 'V2ALL-CACHE-POSITIVE', 'V2ALL-CACHE-NEGATIVE',
    'cache.warm-unknown-no-release', 'cache.warm-accounting-replay', 'cache.refresh-and-idle-retire',
)


CACHE_MANAGER_PG_CASES = (
    'cache.pg-scope-revoke', 'cache.pg-warm-accounting', 'cache.pg-warm-rollback', 'cache.pg-revoked-inflight',
    'cache.pg-deletion-replay', 'cache.pg-competing-quota', 'cache.pg-competing-use-revoke',
    'cache.pg-revoke-crash-windows', 'cache.pg-delete-ack-crash', 'cache.pg-warm-reply-crash', 'cache.pg-stale-warm-result',
)


CACHE_MANAGER_INPUTS = tuple(dict.fromkeys(USAGE_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src/Models/Cache', ROOT / 'packages/agentools-model-adapter/src/Cache',
        ROOT / 'packages/agentools-model-adapter/tests/Cache', ROOT / POSTGRES / 'src/Cache',
        ROOT / POSTGRES / 'src/Usage', ROOT / 'fixtures/platform/v1/cache',
    ) for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.md', '.sql'}
) + (f'{CORE}/src/Models/Time.php', f'{CORE}/src/Models/ModelUsage.php', f'{CORE}/src/Models/CapabilityEvidence.php',
     f'{CORE}/src/Models/Support.php', f'{CORE}/src/Models/Evidence.php',
     'packages/agentools-model-adapter/src/SystemClock.php', 'packages/agentools-model-adapter/composer.json',
     'packages/agentools-model-adapter/composer.lock', 'packages/agentools-model-adapter/vendor/autoload.php',
     'packages/agentools-model-adapter/phpstan.neon', f'{CORE}/phpstan.neon', f'{POSTGRES}/phpstan.neon',
     f'{POSTGRES}/src/Runtime/Connection.php', f'{POSTGRES}/src/Runtime/StorageFailure.php', f'{POSTGRES}/tests/IsolatedDatabase.php',
     f'{POSTGRES}/composer.json', f'{POSTGRES}/composer.lock')))


SUITES[('cache-manager', 'test')] = Suite('cache-manager', 'contract-scripted', 'contract-scripted', CACHE_MANAGER_CASES,
    (sys.executable, '-B', 'packages/agentools-model-adapter/tests/Cache/run.py'), CACHE_MANAGER_INPUTS)


SUITES[('cache-manager', 'pg-test')] = Suite('cache-manager-pg', 'isolated-postgres', 'isolated-postgres', CACHE_MANAGER_PG_CASES,
    (sys.executable, '-B', 'packages/agentools-model-adapter/tests/Cache/run.py', '--postgres'), CACHE_MANAGER_INPUTS, requires_pg=True)


PROVIDER_FALLBACK_CASES = (
    'fallback.before-disclosure-discards-buffer', 'fallback.after-disclosure-requires-segment',
    'fallback.segment-forgery-denied', 'fallback.context-and-actions-persist',
    'fallback.unknown-effect-before-continuation', 'fallback.policy-before-cost-no-escape',
    'fallback.source-mismatch-and-late-packets',
    'cost.fallback-resource-facts-business-ref', 'cost.unknown-correction-replaces-once',
    'cost.sdk-observer-is-telemetry-only', 'cost.cache-miss-does-not-bypass-budget',
    'provider.generate-wire-usage', 'provider.stream-and-tools-proposal-only', 'provider.structured-result',
    'provider.missing-terminal-is-partial', 'provider.cancel-and-errors', 'provider.optional-cache-continuation-attachments',
    'probe.offline-and-unknown-price-fail-closed', 'probe.explicit-data-credential-and-current-owner',
    'probe.calls-and-cumulative-spend-bounded', 'probe.unknown-no-blind-resend', 'probe.partial-stream-remains-unknown',
)


PROVIDER_FALLBACK_INPUTS = tuple(dict.fromkeys(ROUTING_INPUTS + SDK_ADAPTER_INPUTS + CACHE_MANAGER_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / 'conformance/platform/provider-fallback', ROOT / TESTING / 'src/Providers',
    ) for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.md'}
) + ('docs/platform/providers.md', f'{TESTING}/composer.lock', f'{TESTING}/phpstan.neon')))


SUITES[('provider-fallback', 'test')] = Suite('provider-fallback', 'contract-scripted', 'contract-scripted', PROVIDER_FALLBACK_CASES,
    (sys.executable, '-B', 'conformance/platform/provider-fallback/run.py'), PROVIDER_FALLBACK_INPUTS)


HOST_CASES = (
    'ECO-HOST-001', 'ECO-HOST-002', 'host.source-tenant-instance-kind-scope',
    'host.trusted-handle-no-browser-authority', 'host.envelope-required-fields',
    'host.worker-tenant-reset', 'host.slice-tenant-purpose-expiry-revoke',
    'host.current-context-revision-and-identity', 'host.forged-envelope-refused',
    'host.allowed-read-model-projection', 'host.confirmable-write-result-ref',
    'host.write-current-owner-race', 'host.confirmation-binding-expiry-fence',
    'host.owner-revision-and-hash-conflict', 'host.unknown-lookup-lost-ack',
    'host.report-tenant-and-namespace-binding',
    'V2ALL-OWNERSHIP-POSITIVE', 'V2ALL-OWNERSHIP-NEGATIVE', 'V2ALL-OWNERSHIP-FAULT',
    'host.no-direct-owner-access',
)


HOST_INPUTS = tuple(dict.fromkeys(tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src', ROOT / 'php/src/Schema',
        ROOT / 'packages/agentools-laravel/src/Host', ROOT / 'spec/platform/v1/host',
        ROOT / 'conformance/platform/host',
    ) for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php', '.py', '.json', '.md', '.neon'}
) + (
    'packages/agentools-laravel/src/Managed/Input.php', 'packages/agentools-laravel/src/Managed/Entry.php',
    'packages/agentools-laravel/composer.json', 'packages/agentools-laravel/composer.lock',
    f'{CORE}/composer.json', f'{CORE}/composer.lock', f'{CORE}/vendor/autoload.php',
    f'{CORE}/tests/Common/bootstrap.php', f'{CORE}/tests/Common/Harness.php',
    f'{CORE}/tests/Common/JcsAdapter.php', f'{CORE}/tests/Common/TestHost.php',
    'php/vendor/autoload.php', 'php/composer.lock', 'tools/platform_gate.py',
    'tools/tests/test_platform_gate.py', f'{TESTING}/bin/php-tokens.php',
)))


SUITES[('host', 'test')] = Suite('host', 'contract-scripted', 'contract-scripted', HOST_CASES,
    (sys.executable, '-B', 'conformance/platform/host/run.py'), HOST_INPUTS)


SECOND_HOST_CONTRACT_CASES = ('support.context', 'support.tool-intersection', 'support.untrusted-handle')


SECOND_HOST_PG_CASES = ('support.runtime-delivery', 'support.current-guard', 'support.delivery-lost-ack', 'support.owner-revoke', 'support.invalid-context-provider', 'support.source-conflict', 'support.direct-confirmed-action')


SECOND_HOST_CASES = SECOND_HOST_CONTRACT_CASES + SECOND_HOST_PG_CASES


SECOND_HOST_INPUTS = tuple(dict.fromkeys(tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / 'examples/platform/support-host', ROOT / 'conformance/platform/second-host',
        ROOT / 'examples/platform/read-journey', ROOT / 'examples/platform/confirmed-write',
        ROOT / 'examples/platform/direct-action', ROOT / CORE / 'src', ROOT / POSTGRES / 'src',
        ROOT / POSTGRES / 'schema', ROOT / 'packages/agentools-laravel/src/Host',
    ) for p in sorted(base.rglob('*')) if p.is_file() and 'vendor' not in p.parts
      and p.suffix in {'.php', '.py', '.json', '.md', '.sql', '.xml'}
) + ('packages/agentools-testing/tests/Journeys/SecondHostTest.php', 'packages/agentools-testing/phpstan.neon',
     'packages/agentools-core/tests/Actions/Confirmation/Fixture.php',
     'packages/agentools-core/tests/Common/Harness.php', 'packages/agentools-core/tests/Common/JcsAdapter.php',
     'packages/agentools-postgres/tests/IsolatedDatabase.php', 'packages/agentools-postgres/tests/run.py',
     'conformance/platform/read-journey/host.sql', 'tools/storage_chaos.py', 'tools/platform_gate.py', 'tools/tests/test_platform_gate.py')))


SUITES[('second-host', 'test')] = Suite('second-host', 'contract-scripted', 'contract-scripted', SECOND_HOST_CASES,
    (sys.executable, '-B', 'conformance/platform/second-host/run.py'), SECOND_HOST_INPUTS)


HOST_E2E_CASES = ('host-e2e.host-duplicate', 'host-e2e.host-revoke', 'host-e2e.host-revoke-preflight', 'host-e2e.support-conflict',
                  'host-e2e.lost-receipt', 'host-e2e.delivery-outage')


HOST_E2E_INPUTS = tuple(dict.fromkeys(tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT/'conformance/platform/host-e2e', ROOT/'docs/platform/integrations', ROOT/'spec/platform/v1/contract/integrations',
        ROOT/'examples/platform/support-host', ROOT/'examples/platform/read-journey',
        ROOT/CORE/'src', ROOT/POSTGRES/'src', ROOT/POSTGRES/'schema',
        ROOT/'packages/agentools-laravel/src/Host',
    ) for p in sorted(base.rglob('*')) if p.is_file() and 'vendor' not in p.parts
      and p.suffix in {'.php','.py','.json','.md','.sql','.xml'}
) + ('packages/agentools-laravel/tests/Journeys/HostE2eTest.php',
     'packages/agentools-postgres/tests/IsolatedDatabase.php', 'packages/agentools-postgres/tests/run.py',
     'conformance/platform/read-journey/host.sql', 'tools/storage_chaos.py',
     'spec/platform/v1/host/README.md', 'conformance/platform/host/contract.json',
     'conformance/platform/host/change-request.json',
     'tools/platform_gate.py', 'tools/tests/test_platform_gate.py')))


SUITES[('host-e2e', 'e2e')] = Suite('host-e2e', 'local-host-e2e', 'local-host-e2e', HOST_E2E_CASES,
    (sys.executable, '-B', 'conformance/platform/host-e2e/run.py'), HOST_E2E_INPUTS, True)


# evaluation-harness: the evaluator is technical tooling in the development-only testing
# package. Existing runtime/fault runners retain their original gates and tiers.
EVALUATION_CASES = (
    'evaluation.schema-examples', 'evaluation.closed-schema-negative',
    'evaluation.teacher-technical-golden', 'evaluation.second-host-technical-golden',
    'evaluation.domain-insufficient-evidence', 'evaluation.deterministic-scorers',
    'evaluation.hard-invariant-faults', 'evaluation.unknown-not-success',
    'evaluation.not-run-distinct', 'evaluation.tenant-audience-access-negative',
    'evaluation.budget-negative-and-unknown', 'evaluation.case-hash-conflict',
    'evaluation.run-hash-conflict', 'evaluation.tenant-scoped-immutable-identity',
    'evaluation.registry-empty-missing-duplicate-negative', 'evaluation.existing-conformance-exact-links',
    'evaluation.integration-missing-skip-fail-negative', 'evaluation.required-tuple-invalidation',
    'evaluation.qualification-case-set-negative', 'evaluation.result-config-hash-negative',
    'evaluation.fake-production-claim-negative', 'evaluation.no-invented-domain-threshold',
    'evaluation.integration-receipt-required', 'evaluation.local-reference-escape-negative',
    'evaluation.missing-scorer-dependency-negative',
)


EVALUATION_INPUTS = tuple(str(p.relative_to(ROOT)) for base in (
    ROOT / TESTING / 'src/Evaluation', ROOT / TESTING / 'tests/Evaluation',
    ROOT / 'spec/platform/v1/evaluation', ROOT / 'fixtures/platform/v1/evaluation',
) for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.py', '.json', '.md'}) + (
    'tools/platform_gate.py', 'tools/tests/test_platform_gate.py',
)


SUITES[('evaluation-harness', 'test')] = Suite('evaluation-harness', 'contract-scripted', 'contract-scripted',
    EVALUATION_CASES, (sys.executable, '-B', f'{TESTING}/src/Evaluation/runner.py',
                       '--suite', 'evaluation-harness'), EVALUATION_INPUTS)


EVALUATION_INTEGRATIONS = {
    'technical-golden': (('knowledge-journey', 'e2e'), ('read-journey', 'e2e'), ('second-host', 'test')),
    'evaluation-faults': (('provider-fallback', 'test'),),
}


for _name, _keys in EVALUATION_INTEGRATIONS.items():
    _cases = tuple(key[0] + ':' + case for key in _keys for case in SUITES[key].cases)
    _inputs = tuple(dict.fromkeys(EVALUATION_INPUTS + tuple(p for key in _keys for p in SUITES[key].dependencies)))
    SUITES[(_name, 'e2e')] = Suite('evaluation-harness-' + _name, 'local-host-e2e', 'local-host-e2e', _cases,
        (sys.executable, '-B', f'{TESTING}/src/Evaluation/runner.py', '--suite', _name), _inputs, True)


# qualification-rollout: qualification/pinning policies have no provider execution loop.
QUALIFICATION_PARTS = {
    'evidence': ('ECO-EVAL-001','ECO-EVAL-002','ECO-EVAL-003','ECO-EVAL-005','ECO-EVAL-006',
                 'V2-P12-2-TUPLE-POS','V2-P12-2-TIER-POS','V2ALL-EVAL-NEGATIVE'),
    'routing': ('ECO-EVAL-004','qualification.health-does-not-grant',
                'qualification.current-policy-and-revoke','V2ALL-EVAL-FAULT'),
    'canary': ('V2ALL-EVAL-POSITIVE','qualification.canary-measured-owner-bounds',
               'qualification.stable-cohort-and-zero-admission'),
}


QUALIFICATION_PG_CASES = tuple('qualification-pg.' + name for name in (
    'testSnapshotReplayConflictAndRestart','testImmutableSqlAndInsufficientEvidence',
    'testPublicationPinsCanaryRollback','testEmergencyAndRevokeOverPins',
    'testBoundedCompetingAssignments','testAuditFailureRollsBack',
    'testAuthorizationScopeCasAndCompatibility','testSchemaRevisionConflict',
))


QUALIFICATION_CASES = tuple(case for group in QUALIFICATION_PARTS.values() for case in group) + QUALIFICATION_PG_CASES + ('qualification.static-analysis',)


QUALIFICATION_INPUTS = tuple(dict.fromkeys(ROUTING_INPUTS + EVALUATION_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (
        ROOT / CORE / 'src/Models/Qualification', ROOT / CORE / 'tests/Models/Qualification',
        ROOT / POSTGRES / 'src/Qualification', ROOT / POSTGRES / 'tests/Qualification',
        ROOT / 'fixtures/platform/v1/qualification',
    ) for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.sql','.json','.md','.xml','.neon'}
) + (f'{POSTGRES}/vendor/bin/phpstan', f'{POSTGRES}/phpstan.neon', f'{CORE}/phpstan.neon')))


SUITES[('qualification-rollout','test')] = Suite('qualification-rollout','contract-scripted','contract-scripted',QUALIFICATION_CASES,
    (sys.executable,'-B',f'{CORE}/tests/Models/Qualification/run.py'),QUALIFICATION_INPUTS)


SUITES[('qualification-rollout','pg-test')] = Suite('qualification-rollout-pg','isolated-postgres','isolated-postgres',QUALIFICATION_PG_CASES,
    (sys.executable,'-B',f'{POSTGRES}/tests/Qualification/run.py'),QUALIFICATION_INPUTS,True)


# operations: one bounded facade, existing scheduler and existing accounting dispatcher.
OPERATIONS_CONTRACT_CASES = ('operations.command-scope-bounds','operations.redacted-findings','operations.opt-in-command-definitions')


OPERATIONS_FACADE_CASES = ('CM-049','V2ALL-OPS-POSITIVE','CM-050','V2ALL-OPS-NEGATIVE',
    'operations.stable-delivery','V2ALL-OPS-FAULT','operations.invocation-proposal-identities',
    'operations.dependency-corrupt-proof','operations.usage-lost-ack','operations.usage-exact-key',
    'operations.cli-trusted-handle','operations.prune-tombstone','operations.owner-lookup-no-replay','operations.retention-holds')


OPERATIONS_CADENCE_CASES = ('CM-045','scheduler.atomic-rollback','scheduler.crash-after-commit','CM-048')


OPERATIONS_PG_CASES = OPERATIONS_FACADE_CASES + OPERATIONS_CADENCE_CASES


OPERATIONS_ANALYSIS = ['packages/agentools-laravel/vendor/bin/phpstan','analyse','-c',
    'packages/agentools-laravel/phpstan.neon','--no-progress','--memory-limit=512M',
    'packages/agentools-laravel/src/Operations','packages/agentools-laravel/src/Console',
    'packages/agentools-laravel/tests/Operations/Facade','packages/agentools-postgres/src/Usage/Dispatcher.php']


OPERATIONS_INPUTS = tuple(dict.fromkeys(LARAVEL_INPUTS + SCHEDULER_INPUTS + USAGE_RESERVATIONS_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (ROOT/'packages/agentools-laravel/src/Operations',
        ROOT/'packages/agentools-laravel/src/Console',ROOT/'packages/agentools-laravel/tests/Operations/Facade')
    for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.xml','.neon','.md'}
) + ('docs/platform/operations.md',)))


OPS_BASE = 'packages/agentools-laravel/tests/Operations/Facade'


SUITES[('operations-contract','test')] = Suite('operations-contract','contract-scripted','contract-scripted',OPERATIONS_CONTRACT_CASES,
    ('php',f'{OPS_BASE}/contract.php'),OPERATIONS_INPUTS)


SUITES[('operations-calendar','test')] = Suite('operations-calendar','unit','unit',SCHEDULER_CALENDAR_CASES,
    (sys.executable,'-B','extensions/scheduler/tests/calendar.py'),OPERATIONS_INPUTS)


SUITES[('operations-facade','pg-test')] = Suite('operations-facade','isolated-postgres','isolated-postgres',OPERATIONS_FACADE_CASES,
    (sys.executable,'-B',f'{OPS_BASE}/run.py'),OPERATIONS_INPUTS,True)


SUITES[('operations-cadence','pg-test')] = Suite('operations-cadence','isolated-postgres','isolated-postgres',OPERATIONS_CADENCE_CASES,
    (sys.executable,'-B','extensions/scheduler/tests/run.py','--filter',
        'testConcurrentScanners|testAtomicRollbackAndPendingBatchRecovery|testCrashAfterCommit|testCurrentRevocationBeforeDispatch'),OPERATIONS_INPUTS,True)


SUITES[('operations','pg-test')] = Suite('operations-pg','isolated-postgres','isolated-postgres',OPERATIONS_PG_CASES,
    (sys.executable,'-B',f'{OPS_BASE}/pg.py'),OPERATIONS_INPUTS,True)


SUITES[('operations','test')] = Suite('operations','contract-scripted','contract-scripted',
    OPERATIONS_CONTRACT_CASES + SCHEDULER_CALENDAR_CASES + OPERATIONS_PG_CASES + ('operations.static-analysis','operations.composer-valid'),
    (sys.executable,'-B',f'{OPS_BASE}/suite.py'),OPERATIONS_INPUTS)


# observability: closed metadata projection, bounded metrics, separate encrypted diagnostics and real guard regression.
OBSERVABILITY_CONTRACT_CASES = ('CM-044','V2ALL-PRIVACY-POSITIVE','observability.bounded-metrics',
    'V2ALL-PRIVACY-NEGATIVE','V2ALL-PRIVACY-FAULT')


OBSERVABILITY_PG_CASES = ('privacy.encrypted-diagnostic-access','privacy.audit-resolver-revoke',
    'privacy.expiry-tenant-integrity','privacy.diagnostic-reset-quarantine','privacy.retention-tombstone','privacy.audit-durable-graph',
    'privacy.managed-trace-entry-parity','privacy.managed-failure-policy','privacy.managed-worker-reset','privacy.operations-readonly-audit','privacy.unknown-outcomes')


OBSERVABILITY_CRON_CASES = ('CM-048','scheduler.common-guards-source-binding')


OBSERVABILITY_ANALYSIS = ['packages/agentools-laravel/vendor/bin/phpstan','analyse','-c',
    'packages/agentools-laravel/phpstan.neon','--no-progress','--memory-limit=512M',
    'packages/agentools-core/src/Observability','packages/agentools-core/tests/Observability',
    'packages/agentools-laravel/src/Observability','packages/agentools-laravel/tests/Observability',
    'packages/agentools-laravel/src/Managed/Composition.php','packages/agentools-laravel/src/Managed/HostBindings.php',
    'packages/agentools-laravel/src/Operations/Facade.php']


OBSERVABILITY_INPUTS = tuple(dict.fromkeys(OPERATIONS_INPUTS + SECURITY_INPUTS + tuple(
    str(p.relative_to(ROOT)) for base in (ROOT/CORE/'src/Observability',ROOT/CORE/'tests/Observability',
        ROOT/'packages/agentools-laravel/src/Observability',ROOT/'packages/agentools-laravel/tests/Observability',
        ROOT/'fixtures/platform/v1/redaction') for p in sorted(base.rglob('*'))
    if p.is_file() and p.suffix in {'.php','.py','.json','.xml','.md'}
) + ('docs/platform/security.md',)))


OBS_BASE = 'packages/agentools-laravel/tests/Observability'


SUITES[('observability-contract','test')] = Suite('observability-contract','contract-scripted','contract-scripted',OBSERVABILITY_CONTRACT_CASES,
    ('php',f'{CORE}/tests/Observability/contract.php'),OBSERVABILITY_INPUTS)


SUITES[('observability-durable','pg-test')] = Suite('observability-durable','isolated-postgres','isolated-postgres',OBSERVABILITY_PG_CASES,
    (sys.executable,'-B',f'{OBS_BASE}/run.py'),OBSERVABILITY_INPUTS,True)


SUITES[('observability-cron','pg-test')] = Suite('observability-cron','isolated-postgres','isolated-postgres',OBSERVABILITY_CRON_CASES,
    (sys.executable,'-B','extensions/scheduler/tests/run.py','--filter','testCurrentRevocationBeforeDispatch|testCommonGuardDenialAndSourceSubstitution'),OBSERVABILITY_INPUTS,True)


SUITES[('observability-accounting','pg-test')] = Suite('observability-accounting','isolated-postgres','isolated-postgres',('managed.accounting-failure',),
    (sys.executable,'-B','packages/agentools-laravel/tests/Composition/run.py','--filter','testAccountingFailureIsNotOptionalTelemetry'),OBSERVABILITY_INPUTS,True)


SUITES[('observability-security','test')] = Suite('observability','contract-scripted','contract-scripted',
    OBSERVABILITY_CONTRACT_CASES + OBSERVABILITY_PG_CASES + OBSERVABILITY_CRON_CASES
        + ('managed.accounting-failure','observability.static-analysis','observability.composer-valid'),
    (sys.executable,'-B',f'{OBS_BASE}/suite.py'),OBSERVABILITY_INPUTS)


# baseline-incidents: measurement and incident handoff only, never a live provider call.
BASELINE_CASES = ('baseline.recorded-measurements','baseline.actual-golden-fault',
    'incidents.required-playbooks','live.complete-is-not-qualified','live.missing-bindings-refused',
    'live.data-spend-fail-closed','live.stale-incomplete-evidence-refused','live.offline-no-io')


BASELINE_INPUTS = tuple(dict.fromkeys(EVALUATION_INPUTS + (
    'docs/platform/incidents/README.md',
    'conformance/platform/live/baseline.py','conformance/platform/live/probe.py',
    'conformance/platform/live/test_baseline.py','conformance/platform/live/run.py',
    'fixtures/platform/v1/qualification/live-probe-recipe.json',)))


SUITES[('baseline-incidents','test')] = Suite('baseline-incidents','contract-scripted','contract-scripted',BASELINE_CASES,
    (sys.executable,'-B','conformance/platform/live/run.py'),BASELINE_INPUTS)


# bootstrap-recovery: clean target bootstrap, real crash matrix and isolated backup restore.
BOOTSTRAP_RESTORE_CASES = ('bootstrap.restore-projection-usage',)


BOOTSTRAP_RECOVERY_CASES = ('CUT-001','V2ALL-MIGRATION-POSITIVE',
    'V2ALL-MIGRATION-NEGATIVE','V2ALL-MIGRATION-FAULT')


BOOTSTRAP_RECOVERY_INPUTS = tuple(dict.fromkeys(READ_JOURNEY_INPUTS + WRITE_RECOVERY_INPUTS
    + USAGE_RESERVATIONS_INPUTS + tuple(str(p.relative_to(ROOT)) for base in (
        ROOT/'packages/agentools-postgres/tests/Recovery', ROOT/'conformance/platform/bootstrap-recovery')
        for p in sorted(base.rglob('*')) if p.is_file() and p.suffix in {'.php','.py','.xml','.md'})
    + ('spec/platform/v1/contract/bootstrap.json','docs/platform/bootstrap-recovery.md')))


SUITES[('bootstrap-restore','pg-test')] = Suite('bootstrap-recovery-restore','isolated-postgres','isolated-postgres',
    BOOTSTRAP_RESTORE_CASES,(sys.executable,'-B','conformance/platform/bootstrap-recovery/pg.py'),
    BOOTSTRAP_RECOVERY_INPUTS,requires_pg=True)


SUITES[('bootstrap-recovery','e2e')] = Suite('bootstrap-recovery','local-host-e2e','local-host-e2e',
    BOOTSTRAP_RECOVERY_CASES,(sys.executable,'-B','conformance/platform/bootstrap-recovery/run.py'),
    BOOTSTRAP_RECOVERY_INPUTS,requires_pg=True)


# sdk-full-parity: real cross-SDK identity parity and fail-closed evidence controls.
SDK_FULL_PARITY_CASES = ('REG-001','V2ALL-EVIDENCE-POSITIVE',
    'V2ALL-EVIDENCE-NEGATIVE','V2ALL-EVIDENCE-FAULT')


SDK_FULL_PARITY_INPUTS = tuple(dict.fromkeys((
    'conformance/platform/sdk-full-parity/identity.php',
    'conformance/platform/sdk-full-parity/identity.dart',
    'conformance/platform/sdk-full-parity/run.py',
    'tools/platform_gate.py','tools/tests/test_platform_gate.py',
    'tools/private_rc_gate.py','php/composer.lock','dart/agentools/pubspec.lock',
    'php/src/Scenario/ScenarioRunner.php',
    'dart/agentools/lib/src/scenario/scenario_runner.dart',
    'spec/v1/semantic-manifest.json',
    'spec/v1/revision.lock.json',
    'conformance/bin/semantic-parity',
)))


SUITES[('sdk-full-parity','test')] = Suite('sdk-full-parity','contract-scripted','contract-scripted',
    SDK_FULL_PARITY_CASES,(sys.executable,'-B','conformance/platform/sdk-full-parity/run.py'),
    SDK_FULL_PARITY_INPUTS)


SUITES[('package-consumer','test')] = Suite('package-consumer','contract-scripted','contract-scripted',
    ('consumer.fresh-no-dev', 'consumer.isolation-and-guards', 'consumer.optional-absent', 'consumer.negative-controls', 'consumer.contract-bundle'),
    (sys.executable, '-B', 'packages/agentools-laravel/tests/PackageConsumer/run.py'),
    ('packages/agentools-laravel/tests/PackageConsumer/run.py',
     'packages/agentools-laravel/tests/PackageConsumer/consumer.php',
     'packages/agentools-laravel/tests/PackageConsumer/test_consumer.py',
     'spec/platform/v1/contract/export_contract.py', 'spec/platform/v1/contract/test_export_contract.py',
     'docs/platform/downstream-handoff.md', 'spec/platform/v1/contract/downstream-contracts.zip',
     'packages/agentools-laravel/composer.json', 'packages/agentools-core/composer.json',
     'packages/agentools-postgres/composer.json', 'packages/agentools-model-adapter/composer.json',
     'php/composer.json'))
