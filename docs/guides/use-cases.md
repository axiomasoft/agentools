---
title: Use cases
description: Four host-shaped paths. Each one stops at a real method.
---

# Use cases

These are paths through the current API. They are not products. Your package implements history, delivery, the schedule, and any admin screen.

See also [Quick start](../getting-started/quick-start.md), [Actions and idempotency](../concepts/actions-and-idempotency.md), and [Confirmation](../concepts/confirmation.md).

## Call a read tool from a scenario

Use a scenario when the steps are known in advance and each step is one tool. A read does not need a confirmation token. `ActionProfile` side effect `read` does not require one.

1. Implement `ToolPort` in the host package.
2. Build the scenario document with `spec_rev` `2026-09`.
3. Call `ScenarioRunner::run` with a fresh or persisted `IdempotencyKey`.
4. Read `ScenarioResult::$outcome` and `$stepResults`.

The runner does not open your transaction. If a step reads a row, the host decides the isolation.

## Confirm a write, then commit the same arguments

Use this when a person must accept a preview before a write.

1. Resolve the current actor with your `AuthenticatedActorProvider`.
2. Call `ConfirmationService::prepare($actionId, $toolName, $arguments, $preview)`.
3. Show the preview in your UI. Keep the token server-side if you can.
4. On accept, call `commit($token, $arguments)` with the same argument value. A changed payload fails with `ConfirmationFailure::argsMismatch()`.
5. Perform the business write in a transaction you own. Consume succeeding is not that write.

If the tool descriptor changed since prepare, `commit` throws `DescriptorDrift`. Refresh the preview. Do not retry `commit` with the old token.

## Submit a direct action

Use `ActionApplication` when the caller already knows the action. A model proposal is optional. `ActionRequest::$proposalId` may be null.

1. Build an `ExecutionContext` from `HostAuthorization`, not from client JSON.
2. Build an `ActionSubmission` whose canonical input matches `inputHash`.
3. Call `submit`. The registry's `executionView` must allow the definition for the current `ActionAccess`.
4. Poll `status` with the same context. Cancel with `cancel` only through a `CancelRequest` for that context.
5. If the journal stops in `reconciliation_required`, call `reconcile`. Do not mark the action completed because a worker died.

The facade does not authenticate. `submit` calls `ExecutionContext::assertCurrent` on the host port you injected.

## Append the journal inside the host transaction

Use `appendInTransaction` when the journal row must commit with your own tables.

1. Begin a transaction on the PDO you passed to `PdoPostgresEventStore`.
2. Write your business rows.
3. Call `appendInTransaction($tenantId, $actionId, $expectedPrevSeq, $events)`.
4. Commit. If you roll back, the events roll back too. The returned `AppendResult` is not a commit.

`append` is the other method. It commits the journal by itself. Do not call it while you still need to roll the journal back with an uncommitted business write.

External IO happens after commit. A crash in that gap is `effect_unknown` or `delivery_unknown`, not a second blind write. Look the effect up, or leave it for a person.

## Take history, delivery, and a schedule from the host

AgenTools does not store your transcript, send your messages, or run your clock.

| Need | Port you implement | Method |
| --- | --- | --- |
| Read prior turns | `HistorySource` | `recent`, `manifest`, `read` |
| Hand a payload to your channel | `DisclosureDelivery` | `deliver` |
| Fire one planned occurrence | `SchedulePort` | `accept` |
| Show definitions to an operator | `ActionRegistry` | `adminView` |

Put the implementations in your package. Register them next to the other host ports. Do not look for a sink, a scheduler, or an admin UI inside `agentools/sdk`.

`HistorySource::read` takes a `MessageRef`. `DisclosureDelivery::deliver` returns a `DeliveryObservation`. `SchedulePort::accept` returns an `AcceptedTurn` for one tenant, schedule, and planned UTC instant. `adminView` returns a list of arrays. Your screen is separate.

## Test the path without PostgreSQL

Use `AgenTools\TestKit\InMemoryEventStore`, `InMemoryDeduplicationStore`, and `InMemoryConfirmationTokenStore` in PHPUnit. Use `package:agentools/agentools_testkit.dart` in Dart. Use `agentools/platform-testing` for platform fakes such as `FakeHistory` and `RepeatableScheduler`.

None of those belong in a production container. See [Testing](testing.md).
