---
title: PHP SDK
description: What agentools/sdk exports, and what production autoload leaves out.
---

# PHP SDK

Package `agentools/sdk`. Namespace `AgenTools\`. Production code is `php/src` only. PHP 8.4 and 8.5. The Composer constraint is `>=8.4`.

See also [Installation](../installation.md), [Dart SDK](dart-sdk.md), and [Errors](../reference/errors.md). The checked-in surface list is `php/API.md`.

## Use these

| Area | Types |
| --- | --- |
| Tools | `ToolPort`, `ToolDescriptor`, `ToolAnnotations`, `ActionProfile`, `ToolExecutionResult` |
| Scenarios | `ScenarioRunner`, `ScenarioResult`, `ScenarioOutcome`, `ExpressionEvaluator` |
| Idempotency | `IdempotencyCoordinator`, `IdempotencyKey`, `IdempotencyStore`, `ToolIdempotencyCatalog` |
| Confirmation | `ConfirmationService`, `ConfirmationToken`, `ConfirmationTokenStore`, `TokenKeyProvider` |
| Journal | `EventStore`, `PdoPostgresEventStore`, `UncommittedEvent`, `ActionReducer`, `ActionEvent` |
| Canonical JSON | `Canonicalizer`, `PublishedSchemaValidator` |
| Model bridge | `ModelTransportLlmPort`, `LegacyLlmPortTransport` |

`ModelTransportLlmPort` wraps one `AgenToolsPlatform\Core\Models\ModelTransport::generate` call. It needs `agentools/platform-core` on the autoload path. Existing `LlmPort::respond` callers do not gain that dependency unless you construct the bridge.

```php
use AgenTools\Platform\Models\ModelTransportLlmPort;

$port = new ModelTransportLlmPort($transport, $deployment, $mapper);
$port->respond($input); // one generate, then LegacyModelMapper::response
```

`LegacyLlmPortTransport` calls `respond` once. It does not stream.

## Do not use these in production

| Namespace | Why |
| --- | --- |
| `AgenTools\TestKit\` | `FixedClock`, `InMemory*`, `StaticTokenKeyProvider`. Dev autoload only |
| `AgenTools\Reference\` | Examples. Excluded from the production archive |
| `AgenTools\Tests\` | Package tests |

`composer install --no-dev --classmap-authoritative` cannot load those FQCNs. Do not import them from application code.

Not every class under `src/` is a stable promise. Prefer the ports and the facades above. `php/API.md` records the tiers.

## Durable adapters

Construct these when the guarantee must survive a second process:

| Class | Table |
| --- | --- |
| `PdoPostgresConfirmationTokenStore` | `confirmation_consumed_tokens` |
| `PdoPostgresIdempotencyStore` | `agentools_idempotency_leases` |
| `PdoPostgresEventStore` | `agentools_event_streams`, `agentools_events` |

Each takes a PDO in exception mode. `PdoPostgresEventStore` also takes an optional schema name. Apply the v1 SQL once. See [PostgreSQL](postgres.md).

`append` owns its transaction. `appendInTransaction` joins yours and does not commit.

## Scenario identity

```php
$runner->run($scenario, $context, $tools, new IdempotencyKey('at1:run-0001-abcdef'));
$runner->run($scenario, $context, $tools, runId: $persistedRunId);
```

The fourth argument keeps the `IdempotencyKey` derivation. A string `runId` selects the shared JCS identity. Passing both throws `InvalidArgumentException`.

`ActionReducer` defaults to spec revision `v1`. Pass that same string on each `UncommittedEvent::$specRevision`. There is no older revision to fold.

## License

`proprietary` in `php/composer.json`. Do not publish the package.

The reference `RegistryToolPort` hides and rejects tools with empty permission hints. To expose a specific unrestricted tool to bound subjects, pass `allowWithoutPermissions: true` when registering that tool. Tools with hints still require all listed grants.
