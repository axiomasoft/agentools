---
title: Events
description: The action journal, EventStore append rules, and what an event does not prove.
---

# Events

An action journal is an append-only stream per tenant and action. `EventStore` assigns `seq` and `global_position`. Callers pass `expectedPrevSeq` and the uncommitted events. They do not invent sequence numbers.

See also [Confirmation](confirmation.md), [PostgreSQL](../guides/postgres.md), and [Errors](../reference/errors.md).

## Append

```php
use AgenTools\Action\Actor;
use AgenTools\Persistence\PdoPostgresEventStore;
use AgenTools\Persistence\UncommittedEvent;
use AgenTools\Schema\Canonicalizer;

$store = new PdoPostgresEventStore($pdo, new Canonicalizer(), 'app');

$result = $store->append('tenant-1', 'action-1', 0, [
    new UncommittedEvent(
        eventId: 'evt-0001-abcdef',
        kind: 'action_created',
        eventVersion: 1,
        specRevision: 'v1',
        actor: new Actor('user', 'user-1'),
        timestamp: '2026-12-02T00:00:00Z',
        payload: [],
    ),
]);

$result->appended(); // true when outcome is AppendResult::APPENDED
```

`$pdo` must already use `PDO::ERRMODE_EXCEPTION`. The schema argument `app` qualifies tables. It is not `public`, `information_schema`, or a `pg_` name. Omit it only when the connection already resolves `agentools_event_streams` and `agentools_events`.

`append` begins and commits its own transaction. `appendInTransaction` requires a transaction you already opened on that same PDO. Its `AppendResult` does not prove commit. You commit or roll back the whole unit before any external IO.

`load($tenantId, $actionId, $afterSeq = 0, $limit = 500)` returns an `EventStreamPage` of events with `seq` greater than `$afterSeq`.

`AppendResult::IDEMPOTENT_REPLAY` means the same batch was already stored. It is not a license to repeat an external effect.

Dart's durable store is `SqlEventStore`. It takes an executor you inject. The core library does not open a database connection for you.

## Reducer kinds

`ActionReducer::fold` is the lifecycle fold. The default constructor uses spec revision `v1`. An event with another `specRevision` throws `LifecycleException`. Unknown kinds occupy a sequence and do not change the projection.

Known kinds:

| Kind | Effect on status |
| --- | --- |
| `action_created` | First event only. Status becomes `created`. `seq` must be 1 and `expectedPrevSeq` 0 |
| `action_started` | `created` → `running` |
| `input_recorded` | Stays in the current non-terminal status |
| `epoch_started` | Stays. Later effect events must carry this epoch |
| `confirmation_requested` | `running` → `awaiting_confirmation`. Payload `deadline` must be a non-empty string |
| `confirmation_resolved` | From `awaiting_confirmation`. Payload `decision` is `approve` (`running`), `reject` or `revoke` (`rejected`), or `expire` (`expired`) |
| `effect_requested` | `running` → `applying`. Payload `effect_id` is required, and the event must carry an epoch |
| `effect_confirmed` | From `applying` or `reconciliation_required`, back to `running` |
| `effect_failed` | From `applying` or `reconciliation_required`, back to `running` |
| `task_bound` | Recorded while `running` |
| `task_binding_lost` | From `applying`, moves to `reconciliation_required` when an effect is still unresolved |
| `action_completed` | Terminal `completed` |
| `action_failed` | Terminal `failed` |
| `cancellation_requested` | Records the request. Does not by itself cancel |
| `action_cancelled` | Terminal `cancelled` only after a cancellation request and no unresolved effect |

`ActionStatus` values are `created`, `running`, `awaiting_confirmation`, `applying`, `reconciliation_required`, `completed`, `rejected`, `expired`, `failed`, and `cancelled`. Terminal values are the last five. A terminal action rejects further events.

`ScenarioOutcome` is not an action status. A scenario can complete while the action journal is still `running`.

`VersionConflict` means `expectedPrevSeq` does not match the folded sequence. `EventIdCollision` means an event id in the stream is already bound to different content. `JournalIntegrityException` means the hash chain did not check out.

## Audit identifiers

Supply opaque identifiers for audit payload fields ending in `_id` or `_digest`. PHP and Dart accept 1–128 ASCII letters, digits, periods, underscores, colons or hyphens. Replace email addresses and display names with stable opaque references at the producer before upgrading. Keep identifying information out of audit data even when it fits the allowed syntax.

## Observability events

`AgenToolsPlatform\Core\Observability\Event` is a different record. It stores stage, outcome, entry point, and redacted metadata. It does not store the raw request, a secret, or the exception graph. Build it from an `ExecutionContext` you already trust. It is not an action-journal row.

## Delivery is not the journal

Appending `effect_confirmed` records what the journal was given. It does not prove the host delivered anything. `DisclosureDelivery::deliver` is the host port that actually hands a `DisclosurePayload` to the host's sink and returns a `DeliveryObservation`. Implement that port in the host package.

`SchedulePort::accept` is how a planned occurrence enters intake. It is not an event kind. The host implements it.

A completed action does not promise delivery. `ErrorCode::DeliveryUnknown` is `status_lookup` or `manual`.

## Schema

Install the journal tables once with the rest of the v1 schema. Do not plan an upgrade from an older revision. See [PostgreSQL](../guides/postgres.md).

Both SDKs accept at most 512 nested arrays or objects during canonicalization. Flatten deeper structures before submitting arguments, results or journal data.
