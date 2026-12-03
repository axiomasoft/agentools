---
title: Glossary
description: One meaning each for the words these pages use.
---

# Glossary

The pages, the PHP types, and the Dart types use these words with one meaning.

| Term | Meaning | Not |
| --- | --- | --- |
| **Protocol v1** | This private line. Normative text is `spec/v1`. Fixtures are `fixtures/v1`. | An upgrade path from an older revision. There isn't one. |
| **Platform v1** | The additive server contract in `spec/platform/v1`. | A second action-status enum. |
| **Host** | Your application. It authenticates, authorizes, and commits business transactions. | A class named Host in the SDK. |
| **Tool** | One named operation invoked through `ToolPort::call`. | A model, and not an action by itself. |
| **Descriptor** | `ToolDescriptor`. Name, four-line description, JSON schema, annotations, action profile. | The runtime result of a call. |
| **Scenario** | A linear document of steps that `ScenarioRunner` interprets. | An action lifecycle, and not a loop. |
| **Run key** | An `IdempotencyKey` (`at1:…`) that fixes step and compensation keys for one scenario run. | A hash of the tool arguments. |
| **Action** | The durable unit behind `ActionApplication`. It has an `ActionStatus` and a journal. | A scenario outcome. |
| **Effect** | The work an action asks an owner to perform. `EffectClass` is `read`, `write`, or `external`. | Delivery to a person. |
| **Idempotency lease** | The fence `IdempotencyCoordinator` holds while one caller invokes a tool. | A promise that an external system ran once. |
| **Confirmation token** | The token from `ConfirmationService::prepare`, consumed once by `commit`. | An access token, and not a session. |
| **Proposal** | The bound preview inside a confirmation record: actor, arguments fingerprint, descriptor digest, expiry. | A model tool call. Model proposals are a different type. |
| **Event** | One `UncommittedEvent` / `ActionEvent` in an action stream. | An observability `Event`, which is metadata only. |
| **Journal** | The append-only stream `EventStore` keeps for one tenant and action. | A log file, and not an outbox by itself. |
| **Tenant** | The scope stamped on ids, refs, leases, and journal rows. | A user. |
| **Actor** | `AgenTools\Action\Actor`, a type and id stored on a journal event. The confirmation actor comes from `AuthenticatedActorProvider`. | Your user model. You implement the provider. |
| **Descriptor digest** | Canonical hash of a `ToolDescriptor` stored on the proposal. | A content hash of the tool result. |
| **History source** | `HistorySource`. The host package reads its own history. | A transcript store inside AgenTools. |
| **Delivery sink** | The host implementation of `DisclosureDelivery`. | A package that sends messages for you. |
| **Schedule** | `SchedulePort::accept` for one planned occurrence. | A cron runner shipped here. |
| **Admin view** | `ActionRegistry::adminView`. Data for a screen you build. | An admin UI in this repository. |
| **In-memory store** | A test double (`InMemory*` or `agentools/platform-testing`). | A production database. |

JSON object key order for fingerprints and hashes follows RFC 8785 through `AgenTools\Schema\Canonicalizer`. PHP lists and JSON objects are not the same. Pass `stdClass` or `canonicalizeJson` when an empty object matters.

Wire and platform error names are in [Errors](../reference/errors.md). Package roles are in [Packages](../reference/packages.md).
