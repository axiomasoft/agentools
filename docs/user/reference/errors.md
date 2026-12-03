---
title: Errors
description: Tool error codes, platform ErrorCode values, and the exceptions that are not tool results.
---

# Errors

Two channels stay separate. A tool failure is a `ToolExecutionResult`. A broken call, a bad document, or a storage bug throws. Do not catch every `Throwable` and show it to a model as a tool error.

See also [Confirmation](../concepts/confirmation.md), [Events](../concepts/events.md), and `spec/platform/v1/errors.json`.

## ToolError

```php
new ToolError(
    code: 'demo.validation.failed',
    category: 'validation',
    retryable: false,
    title: 'failed',
);
```

`code` matches `<vendor>.<category>.<slug>`. The category segment must equal `category`. `title` must be non-empty. `ErrorCategory` constants are `validation`, `permission`, `not_found`, `precondition`, `conflict`, `unavailable`, `budget`, and `internal`.

`ToolExecutionException` carries a `ToolError`. `IdempotencyCoordinator::call` turns that exception into `ToolExecutionResult::failure`. `ScenarioRunner` treats a failure result as a semantic failure. It treats anything else thrown from the port as a technical failure.

`ProtocolException` is not a tool error. Use it for transport and protocol failures.

## SDK codes

`ToolErrorCode` values. Confirmation factories are listed again in [Confirmation](../concepts/confirmation.md).

| Code | Usual source |
| --- | --- |
| `agentools.validation.idempotency_key_missing` | `IdempotencyKey::required` |
| `agentools.conflict.idempotency_in_flight` | Lease held by someone else |
| `agentools.validation.idempotency_key_reuse` | Same key, different arguments |
| `agentools.conflict.idempotency_lost_lease` | The fence moved |
| `agentools.precondition.idempotency_ambiguous_effect` | Takeover cannot tell whether the effect happened |
| `agentools.precondition.idempotency_capability_unknown` | High-risk tool with capability `unknown` |
| `agentools.conflict.version_conflict` | `VersionConflict` |
| `agentools.conflict.event_id_collision` | `EventIdCollision` |
| `agentools.conflict.event_batch_partial_overlap` | `EventStoreFailure` |
| `agentools.validation.event_batch_empty` | `EventStoreFailure::batchEmpty` |
| `agentools.validation.event_batch_limit` | More than 64 events |
| `agentools.validation.event_id_duplicate_in_batch` | Duplicate id in one batch |
| `agentools.validation.event_id_seq_derived` | Id looks like `ev-…-<digits>` or `ev-{actionId}-` |
| `agentools.validation.event_stream_identity` | Empty tenant or action id |
| `agentools.validation.audit_forbidden_field` | Audit payload rejected |
| `agentools.validation.metric_label_forbidden` | Metric label rejected |
| `agentools.budget.event_page_limit` | `EventStoreFailure::pageLimit` when the limit is outside 1..1000 |
| `agentools.precondition.descriptor_drift` | `DescriptorDrift` |
| `agentools.precondition.confirmation_*` and `agentools.permission.confirmation_*` and `agentools.conflict.confirmation_token_collision` | `ConfirmationFailure` |
| `agentools.permission.foreign_access_token` | `CredentialGuard` when an access token audience is not the resource audience |
| `agentools.precondition.extension_unsupported` | Extension negotiation |
| `agentools.budget.clarification_rounds_exhausted` | `ClarificationSession` |
| `agentools.validation.unknown_result_type` | Result type the SDK will not accept |
| `agentools.budget.limit_exceeded` | A coded limit |
| `agentools.precondition.task_input_required_while_applying` | Task input during apply |
| `agentools.budget.baggage_limit_exceeded` | `BaggageLimitException` path |
| `agentools.validation.canonicalization_failed` | `CanonicalizationException` surfaced as a tool code where a tool boundary requires it |

`CanonicalizationException` and `SchemaValidationException` extend `InvalidArgumentException`. They are not `ToolError`s unless a boundary wraps them.

`LifecycleException` extends `LogicException`. `JournalIntegrityException`, `StaleExecutorEpoch`, `EventIdCollision`, and `VersionConflict` extend it. A bad fold is a bug in the stream or the caller, not a model-facing validation string, until you map it.

`EffectReconciliationRequired` extends `LogicException`. It means an effect needs `ActionApplication::reconcile`, not another blind submit.

`EventStoreFailure` extends `ToolExecutionException`. `IdempotencyFailure` and `ConfirmationFailure` do too. `DescriptorDrift` extends `ToolExecutionException` directly.

## Platform codes

`AgenToolsPlatform\Core\Common\ErrorCode` is the closed platform vocabulary. `ContractViolation` carries one. `PlatformError` adds a `RetryClass`, a `Certainty`, a trace ref, and an optional diagnostic ref. The public message key is `agentools.platform.` plus the code value.

Unknown outcomes must use `Certainty::Unknown` and retry class `status_lookup` or `manual`. The constructor rejects other combinations. A timeout does not prove the effect failed and does not prove usage was zero.

| Code | Allowed `RetryClass` |
| --- | --- |
| `invalid_input` | `never` |
| `cancelled` | `never` |
| `integrity_conflict` | `never`, `manual` |
| `access_denied` | `never`, `after_policy_refresh` |
| `confirmation_invalid` | `never`, `after_policy_refresh` |
| `optimistic_conflict` | `safe_same_key`, `status_lookup` |
| `stale_claim` | `status_lookup` |
| `provider_timeout` | `status_lookup`, `manual` |
| `invocation_unknown` | `status_lookup`, `manual` |
| `effect_unknown` | `status_lookup`, `manual` |
| `delivery_unknown` | `status_lookup`, `manual` |
| `manual_resolution_required` | `status_lookup`, `manual` |
| `deadline_exceeded` | `never`, `status_lookup`, `manual` |
| `deployment_unavailable` | `after_policy_refresh`, `new_invocation` |
| `unauthenticated` | `after_policy_refresh` |
| `policy_conflict` | `after_policy_refresh` |
| `stale_context` | `after_policy_refresh` |
| `confirmation_required` | `after_policy_refresh` |
| `capability_unavailable` | `after_policy_refresh` |
| `admission_denied` | `after_policy_refresh` |

`RetryClass` string values are `never`, `safe_same_key`, `status_lookup`, `new_invocation`, `after_policy_refresh`, and `manual`.

`spec/platform/v1/errors.json` is the same vocabulary plus the dated SDK codes each platform code may wrap. Do not invent a new wire code for a provider failure. Map it.

`Executor::execute` turns an unexpected throwable into `ContractViolation(ErrorCode::PolicyConflict)`. `LifecycleFailure` is not rewritten. It poisons the Laravel scope.

## PostgreSQL

`MigrationException` means the schema install cannot proceed. Empty history on a schema you just created is fine. A checksum mismatch or a history that is not a prefix of the shipped files is not an error you skip. There is no upgrade from an older revision. See [PostgreSQL](../guides/postgres.md).

`Connection` throws `InvalidArgumentException` for a bad schema name and `LogicException` from `assertIdle` when the PDO is already in a transaction.

## What not to retry

| Situation | Do |
| --- | --- |
| `confirmation_token_spent` | Stop. The token was used |
| `confirmation_args_mismatch` | Stop. Prepare a new proposal |
| `descriptor_drift` | Stop. The tool card changed |
| `idempotency_key_reuse` | Stop. The key belongs to other arguments |
| `effect_unknown` or `delivery_unknown` | Look up status, or hand it to a person. Do not submit a new key to "be sure" |
| `invalid_input` | Fix the request. `never` means do not retry it unchanged |
