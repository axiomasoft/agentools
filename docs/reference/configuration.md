---
title: Configuration
description: Constructor arguments and host bindings. There is no published config file.
---

# Configuration

Nothing in these packages publishes `config/agentools.php` or an `.env` prefix. If a guide invents `AGENTOOLS_*`, it is wrong. You pass values to constructors, or you pass them to `HostBindings`.

See also [Laravel](../guides/laravel.md), [PostgreSQL](../guides/postgres.md), and [Confirmation](../concepts/confirmation.md).

## ConfirmationService

| Argument | Constraint |
| --- | --- |
| `issuer`, `audience` | Non-empty strings. Checked in the constructor |
| Ports | Key provider, token store, actor provider, clock, descriptor registry, context resolver, policy resolver, record store, approval reader, authorizer, `Canonicalizer` |
| `prepare` preview | `array<string, mixed>` stored on the proposal. It is not authorization |

Policy TTL is the `confirmationTtlSeconds` field on `ResolvedPolicy`, applied as `now + those seconds` at prepare. It is not an env var.

## IdempotencyCoordinator

| Argument | Default | Constraint |
| --- | --- | --- |
| `tenantId`, `actionId` | — | Non-empty |
| `leaseDuration` | `PT30S` | `DateInterval` passed to the store |
| `probe` | `null` | Optional `ExternalEffectProbe` |
| `clock` | `null` | Optional closure returning `DateTimeImmutable`. Null uses UTC `now` |
| Catalog | — | Map of tool name to `ToolIdempotencyCapability`, plus an optional side-effect map |

The idempotency key grammar is fixed: `^at1:[A-Za-z0-9_-]{8,128}$`. You cannot configure a different prefix.

## Event store

| Argument | Constraint |
| --- | --- |
| PDO | `ERRMODE_EXCEPTION` |
| `Canonicalizer` | Default `new Canonicalizer()` |
| `schema` | `null`, or one lowercase identifier that is not `public`, `information_schema`, or `pg_*` |
| `load` limit | Default 500 |

`ActionReducer`'s spec revision defaults to `2026-09`. Events must carry that same `specRevision` unless you constructed a different reducer. These pages do not describe an older revision.

Batch size is capped at 64 events by `EventStoreSupport`. That cap is code, not configuration.

## ScenarioRunner

| Argument | Constraint |
| --- | --- |
| `ExpressionEvaluator` | Optional. Default `new ExpressionEvaluator()` |
| `spec_rev` on the document | `2026-09` in this checkout |
| Steps | At most 64 |
| Run identity | An `IdempotencyKey`, or a `runId`, not both |

## PostgreSQL

| Argument | Constraint |
| --- | --- |
| `Migrator` schema | Application schema you already created. One install. No upgrade |
| `Connection` schema | Same grammar as the migrator |
| `FileEncryptedPayloadStore` | Only with `ext-sodium` and your key provider |

`Migrator::migrate` takes an optional directory. The default is the `migrations` directory next to `src`. Pointing it somewhere else is still one install of whatever SQL is there. It does not become an upgrade tool.

## Model adapter

| Argument | Default | Constraint |
| --- | --- | --- |
| `CurlTransport` CA file | `null` | Empty string is rejected |
| `CurlTransport` `maxBytes` | `8388608` | At least 1 |
| `Anthropic\Transport` clock | `SystemClock` | Closure returning `UtcInstant` |
| Endpoint | `Transport::ENDPOINT` | Not a config key |

`CredentialProvider` and `CurrentGuard` have no settings object. You implement the methods.

`ModelRequest` fields (snapshot ref, credential ref, deadline, tools, cache) are per call. They are not process configuration.

## Laravel HostBindings

There is no published config. The configuration is the `HostBindings` constructor. See [Laravel](../guides/laravel.md) for the parameter list.

`agentools.testing` is a container binding, not a config file. It is accepted only when `env` is `testing`.

Command defaults that are easy to miss:

| Flag | Default |
| --- | --- |
| `agentools:doctor` and the other operation commands | Dry run. Pass `--apply` to mutate |
| `--limit` | 50, bounded to 1..100 |
| `agentools:run` | One `input_ref`. No flags |
| `Input` entry | `Entry::Managed` |

## Platform hash domain

Canonical hashes in the platform spec use revision `platform/v1` inside the hashed object (`spec/platform/v1`). Action definition hashes use `platform/action-definition/v1`. You do not set these strings in config. Constructors stamp them.

## Extension points have no switches

`HistorySource`, `DisclosureDelivery`, `SchedulePort`, and the admin screen are not feature flags. Implement the three ports in your package. Build the screen from `ActionRegistry::adminView`. Omitting a port means that path does not exist. It does not fall back to an in-memory store.
