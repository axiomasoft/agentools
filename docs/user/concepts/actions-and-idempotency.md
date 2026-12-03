---
title: Actions and idempotency
description: Direct ActionApplication submits, and the fenced IdempotencyCoordinator.
---

# Actions and idempotency

A scenario step calls a tool. An action is the durable unit the platform submits, reads, cancels, and reconciles. Idempotency stops a retry from applying the same tool call twice. It does not promise exactly-once external side effects.

See also [Tools and scenarios](tools-and-scenarios.md), [Confirmation](confirmation.md), and [Events](events.md).

## Direct actions

`ActionApplication` is the headless facade in `agentools/platform-core`. Effects, journals, confirmation tokens, and atomic dedup belong to the adapter behind `ActionLifecycle`. The facade checks the current host, the registry, and the input schema, then submits.

```php
public function submit(ActionSubmission $submission): ActionReceipt;

public function status(ActionId $id, ExecutionContext $context): ActionView;

public function cancel(ActionId $id, CancelRequest $request): CancelReceipt;

public function reconcile(ActionId $id, ReconcileRequest $request): ReconcileReceipt;
```

`ActionRequest` is usable without a model proposal. `proposalId` may be null. Every ref on the request must belong to the same tenant as `ExecutionContext`. The host builds that context. Do not hydrate it from model or browser JSON.

`ActionRegistry::executionView` returns the registration the current `ActionAccess` allows. `modelView` is the list a model may see. `adminView` is a trusted projection of definition metadata. It is data. It is not an executable config and it is not an admin UI.

`ActionDefinition` is code. Its content hash uses revision `platform/action-definition/v1`. `idempotencyCapability` on that definition is one of `native_key`, `read_before_write`, `none`, or `unknown`. `EffectClass` is `read`, `write`, or `external`.

`HostAuthorization::authorize` authenticates the session and purpose and returns `HostIdentity`. Call `ExecutionContext::assertCurrent` with that port at each owner write. An old authorization ref is evidence, not a permanent grant.

## Idempotency key

```php
new IdempotencyKey('at1:run-0001-abcdef');
```

The value matches `^at1:[A-Za-z0-9_-]{8,128}$`. The SDK does not derive this key from call arguments. `IdempotencyKey::required` throws `IdempotencyFailure` with `agentools.validation.idempotency_key_missing` when the commit boundary has no key.

Dart constructs the same type: `IdempotencyKey('at1:run-0001-abcdef')`.

## Coordinator

`IdempotencyCoordinator` implements `ToolPort`. You pass the store, the catalog, the inner tools, a `Canonicalizer`, the tenant id, and the action id. The default lease is 30 seconds. When injecting time in PHP, pass a contract Clock instance directly. Migrate closures to implementations of Clock with a now() method that returns DateTimeImmutable.

```php
public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
```

`call` catches `ToolExecutionException` and returns `ToolExecutionResult::failure`. Other failures still throw.

In PHP, implement `HeartbeatToolPort::callWithHeartbeat` for work that spans several lease intervals. Call the supplied closure between bounded work units, before the current lease expires, and propagate any renewal failure. Size the lease to cover the longest blocking operation plus scheduling delay. A worker that stops renewing can be replaced when its lease expires.

The fence protects the stored outcome. A paused worker can resume after takeover, and an external request already sent can still complete. For one durable external effect, the downstream service must atomically deduplicate the forwarded key. A read-before-write probe may report absence only when it can also rule out a late write by the previous worker. Use `at_most_once_only` when the service provides neither guarantee and reconcile ambiguous outcomes manually.

The catalog decides takeover behavior:

| `ToolIdempotencyCapability` | Use |
| --- | --- |
| `native_key` | The tool itself deduplicates on the key |
| `read_before_write` | The host can read whether the effect happened before it writes again |
| `compensatable` | A failed attempt can be compensated |
| `at_most_once_only` | Do not take over a lost lease by calling the tool again |
| `unknown` | Allowed for low-risk tools. A high-risk tool (`side_effect` other than `read` or `draft`, default `write`) fails with `agentools.precondition.idempotency_capability_unknown` |

`isHighRisk` reads the side-effect map you passed into `ToolIdempotencyCatalog`. An omitted tool defaults to `write`.

Acquisition states:

| `DeduplicationState` | Result |
| --- | --- |
| `New` | This caller holds the lease and invokes the inner port |
| `DuplicateCompleted` | The stored result is returned. The inner port is not called |
| `ConcurrentInFlight` | Failure `agentools.conflict.idempotency_in_flight` |

A lost lease surfaces as `agentools.conflict.idempotency_lost_lease`. Reusing a key with different canonical arguments surfaces as `agentools.validation.idempotency_key_reuse`.

The fingerprint is `ArgumentsFingerprint::fromArguments($arguments, $canonicalizer)`. Two calls match only when that canonical form matches.

## Stores

`IdempotencyStore` is the port. Production uses `PdoPostgresIdempotencyStore` against `agentools_idempotency_leases`. The optional schema argument qualifies the table. It does not change the connection `search_path`.

`AgenTools\TestKit\InMemoryDeduplicationStore` and Dart `InMemoryDeduplicationStore` are test doubles. They are not loaded by production autoload. See [Testing](../guides/testing.md) and [PostgreSQL](../guides/postgres.md).

## What is not promised

A completed lease record means this process stored a result under that key. It does not mean an external system applied the effect once. If the tool returns success before the external system is durable, or the process dies after the external call and before `complete`, the host must look the effect up or refuse a second attempt. `ExternalEffectProbe` is the optional port on the coordinator for that lookup.

Platform `ErrorCode::EffectUnknown` uses retry class `status_lookup` or `manual`. Do not treat unknown as failed, and do not treat unknown as success.
