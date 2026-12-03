---
title: Confirmation
description: How ConfirmationService binds a token to an actor, arguments, descriptor, and policy.
---

# Confirmation

Confirmation is a second step for a write. `prepare` records a proposal and returns a token. `commit` consumes that token once, for the same actor and the same arguments. The host still authenticates the actor and still authorizes the commit.

See also [Actions and idempotency](actions-and-idempotency.md), [Events](events.md), and [Errors](../reference/errors.md).

## Service

`ConfirmationService` takes its security inputs from constructor ports. It does not read them from the token alone.

Ports you supply:

| Port | Role |
| --- | --- |
| `TokenKeyProvider` | Signing and verification keys |
| `ConfirmationTokenStore` | One-time consume |
| `AuthenticatedActorProvider` | Current actor |
| `Clock` | `now` for expiry and not-before |
| `ToolDescriptorRegistry` | Current descriptor |
| `AuthorizationContextResolver` | Tenant context for this action and tool |
| `ConfirmationPolicyResolver` | Whether commit is allowed, for how long, and by which principal |
| `ConfirmationRecordStore` | The proposal record |
| `ApprovalEvidenceReader` | Quorum and separation evidence |
| `ConfirmationAuthorizer` | A fresh authorization check at commit |
| `Canonicalizer` | Argument fingerprint and descriptor digest |

`issuer` and `audience` are required strings. `prepare` needs an action id, a tool name, the arguments, and a preview array. `commit` needs the token string and the same arguments.

```php
$token = $confirmation->prepare($actionId, 'reserve_slot', $arguments, $preview);
$confirmation->commit($token->value, $arguments);
```

`prepare` fails closed when the descriptor is missing, the context tenant differs from the actor, the policy is missing, `allowsCommit` is false, or `validUntil` is not in the future.

`commit` parses the token with `TokenEnvelope::parse`, loads the record, and checks tenant, token digest, proposal id, version, action, tool, and principal. It then checks expiry, the argument fingerprint, and the descriptor digest. Digest mismatch throws `DescriptorDrift` (`agentools.precondition.descriptor_drift`), not a generic confirmation failure.

Consume happens through `ConfirmationTokenStore::consume` with `TokenPurpose::Confirmation` before the policy is resolved again. A second present of the same token fails with `agentools.precondition.confirmation_token_spent`.

## Proposal state

`ProposalState` is `pending`, `approved`, `rejected`, `revoked`, `expired`, or `superseded`. The token's purpose is separate. `TokenPurpose` is the store's consume scope, not the proposal state.

## Platform gateway

`AgenToolsPlatform\Core\Actions\Confirmation\ConfirmationGateway` is the platform port used when an action requires confirmation:

```php
public function prepare(ActionSubmission $submission): Preview;
public function approve(string $token, ActionSubmission $submission): void;
public function commit(string $token, ActionSubmission $submission): ConfirmedAction;
```

The gateway does not take a required-or-allow flag from the caller. The trusted ports decide. A constructed `ConfirmedAction` is not enough to perform the host's own mutation. The host repeats its permission check in the same transaction as the write.

PostgreSQL composition uses `AgenToolsPlatform\Postgres\Confirmation\Service` and `Sealer` behind that port. Laravel passes the sealer and the key provider on `HostBindings`. See [Laravel](../guides/laravel.md).

## Store

Production consume uses `PdoPostgresConfirmationTokenStore` and the table `confirmation_consumed_tokens`. Apply that table from the v1 schema once. See [PostgreSQL](../guides/postgres.md).

`AgenTools\TestKit\InMemoryConfirmationTokenStore` is a test double. Do not bind it in production. `HostBindings::assertProduction` rejects class names that contain `InMemory`, `Fake`, `Scripted`, `Test`, or `Testing`.

## Failures

`ConfirmationFailure` extends `ToolExecutionException`. Factory methods map to stable codes:

| Method | Code |
| --- | --- |
| `argsMismatch` | `agentools.precondition.confirmation_args_mismatch` |
| `expired` | `agentools.precondition.confirmation_expired` |
| `spent` | `agentools.precondition.confirmation_token_spent` |
| `principalMismatch` | `agentools.permission.confirmation_principal_mismatch` |
| `tokenInvalid` | `agentools.validation.confirmation_token_invalid` |
| `recordMissing` | `agentools.precondition.confirmation_record_missing` |
| `contextMismatch` | `agentools.permission.confirmation_context_mismatch` |
| `policyDenied` | `agentools.permission.confirmation_policy_denied` |
| `policyChanged` | `agentools.precondition.confirmation_policy_changed` |
| `approvalMissing` | `agentools.permission.confirmation_approval_missing` |
| `approvalStale` | `agentools.precondition.confirmation_approval_stale` |
| `approvalMismatch` | `agentools.precondition.confirmation_approval_mismatch` |
| `quorumInsufficient` | `agentools.permission.confirmation_quorum_insufficient` |
| `separationViolation` | `agentools.permission.confirmation_separation_violation` |
| `authorizationDenied` | `agentools.permission.confirmation_authorization_denied` |
| `keyDenied` | `agentools.permission.confirmation_token_key_denied` |
| `tokenBindingMismatch` | `agentools.permission.confirmation_token_binding_mismatch` |
| `notYetValid` | `agentools.precondition.confirmation_token_not_yet_valid` |
| `collision` | `agentools.conflict.confirmation_token_collision` |

Change the arguments between prepare and commit and you get `argsMismatch`. Change the descriptor and you get `DescriptorDrift`. Change the policy so commit is no longer allowed and you get `policyDenied` or `policyChanged`.

Platform `ErrorCode::ConfirmationRequired` retries with `after_policy_refresh`. `ConfirmationInvalid` retries with `never` or `after_policy_refresh`. Neither code means the effect ran.

## Confirmation store migration

In PHP, implement `ConfirmationTokenStore::consume` with a `void` return type. Normal return means the presentation was admitted. Replays and collisions raise `ConfirmationFailure`. Remove checks for `TokenConsumeAdmission::Accepted`. Implement `refineOutcome` with a `TokenConsumeOutcome` parameter and persist its backing value after validating that it is a final outcome.

Both SDKs spend the token after checking the signed bindings and before rechecking current policy, approvals and authorization. A refusal at those later checks leaves the token spent. Prepare a fresh token before trying again with changed permissions or approvals.
