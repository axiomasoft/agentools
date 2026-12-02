---
title: Introduction
description: What AgenTools is, what the host still owns, and where to read next.
---

# Introduction

AgenTools is a private protocol and a set of PHP and Dart libraries for tools, scenarios, confirmed actions, and an append-only action journal. Protocol revision **v1** lives in `spec/v1`. Shared fixtures live in `fixtures/v1`. The platform contract stays in `spec/platform/v1`.

There is no upgrade from an older revision.

The host owns authentication, authorization, and transactions. AgenTools does not ship a user table, a login flow, or a permission product.

```php
use AgenTools\Contracts\ToolPort;
use AgenTools\Error\ToolExecutionResult;
use AgenTools\Idempotency\IdempotencyKey;
use AgenTools\Scenario\ScenarioRunner;

$tools = new class implements ToolPort {
    public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
    {
        return ToolExecutionResult::success(['reservation_id' => $tool]);
    }
};

$scenario = [
    'scenario_id' => 'pay',
    'spec_rev' => '2026-09',
    'steps' => [
        ['id' => 'one', 'tool' => 'one', 'input_map' => []],
    ],
];

$result = (new ScenarioRunner())->run($scenario, [], $tools, new IdempotencyKey('at1:run-0001-abcdef'));
$result->outcome->value; // COMPLETED
```

`ScenarioRunner::run` in this checkout accepts `spec_rev` `2026-09`. That string is the revision compiled into the runner. It is not a second product line, and these pages do not describe an upgrade onto it.

## What you get

- **Tools.** A `ToolPort` calls one tool with an idempotency key. A `ToolDescriptor` records the published name, schema, annotations, and action profile.
- **Scenarios.** `ScenarioRunner` walks a linear step list. It can compensate successful steps in reverse. It does not loop.
- **Actions.** `ActionApplication::submit` accepts a direct action. The model does not have to propose it. Status, cancel, and reconcile are separate methods.
- **Idempotency.** `IdempotencyCoordinator` fences a tool call with a lease. A completed duplicate returns the stored result. Exactly-once external side effects are not promised.
- **Confirmation.** `ConfirmationService::prepare` issues a token. `commit` consumes it only when the actor, arguments, descriptor digest, and policy still match.
- **Events.** `EventStore::append` writes one batch to an action journal. The store assigns `seq`. Callers do not.
- **Two SDKs.** PHP `agentools/sdk` (`AgenTools\`) and Dart `package:agentools/agentools.dart`. Platform packages add PostgreSQL, Laravel composition, and a proposal-only model transport.

## What AgenTools is not

- **Not a public package.** Nothing here is on Packagist or pub.dev. Do not add a registry badge or a public `composer require` / `dart pub add` URL.
- **Not an identity system.** The host authenticates the actor and decides authorization.
- **Not a transaction manager for your database.** Durable adapters either own one store transaction or join a transaction you already opened. They do not commit your business write.
- **Not an in-memory production store.** `InMemory*` types and `agentools/platform-testing` are for tests.
- **Not a chat, course, or media product.** History, delivery, schedules, and admin UI are extension points. Implement them in the host package.

## Extension points

| Port | Contract | Who implements it |
| --- | --- | --- |
| History | `AgenToolsPlatform\Core\Context\History\HistorySource` | The host package. It returns current, visible history. |
| Delivery | `AgenToolsPlatform\Core\Security\DisclosureDelivery` | The host package. `deliver` returns a `DeliveryObservation`. |
| Schedule | `AgenToolsPlatform\Core\Scheduling\SchedulePort` | The host package. `accept` binds one planned occurrence to intake. |
| Admin UI | `ActionRegistry::adminView` | Data only. The host package draws the screen. There is no admin UI class in these packages. |

## Packages

| Package | Role |
| --- | --- |
| `agentools/sdk` | Protocol contracts, scenario runner, confirmation, idempotency, event store |
| `agentools/platform-core` | Actions, context, model values, host ports |
| `agentools/platform-postgres` | One PostgreSQL schema install and repositories |
| `agentools/platform-laravel` | Explicit Laravel 12 composition. No routes |
| `agentools/platform-model-adapter` | Proposal-only HTTP transports |
| `agentools/platform-testing` | Dev-only fakes and fault injection |
| `agentools` (Dart) | The same protocol core. `publish_to: none` |
| `agentools_mcp_dart` | Private MCP companion. Path-depends on core from the same checkout |

## Documentation

| | |
| --- | --- |
| Getting started | [Installation](installation.md) · [Quick start](quick-start.md) |
| Concepts | [Tools and scenarios](../concepts/tools-and-scenarios.md) · [Actions and idempotency](../concepts/actions-and-idempotency.md) · [Confirmation](../concepts/confirmation.md) · [Events](../concepts/events.md) · [Glossary](../concepts/glossary.md) |
| Guides | [Use cases](../guides/use-cases.md) · [PHP SDK](../guides/php-sdk.md) · [Dart SDK](../guides/dart-sdk.md) · [Laravel](../guides/laravel.md) · [PostgreSQL](../guides/postgres.md) · [Model adapter](../guides/model-adapter.md) · [Testing](../guides/testing.md) |
| Reference | [Packages](../reference/packages.md) · [Configuration](../reference/configuration.md) · [Errors](../reference/errors.md) |

## Requirements

| | Supported |
| --- | --- |
| PHP | 8.4 and 8.5 |
| Dart | 3.13.7 |
| PostgreSQL | 18, for `agentools/platform-postgres` and the durable SDK stores |
| Laravel | 12, only if you install `agentools/platform-laravel` |
| Node.js | 26, only to run the MCP conformance runner in `conformance/mcp` |

Package constraints in Composer are `php: >=8.3`. The Dart SDK constraint is `^3.11.0`. Test and ship on the versions in the table.

Next: [Installation](installation.md).
