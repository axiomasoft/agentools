---
title: Packages
description: Composer and pub package names, namespaces, and what each one refuses to own.
---

# Packages

Private packages only. No Packagist name is published. No pub.dev package is published. Versions in this checkout are `dev-main` for PHP path repositories and `0.0.1` for the Dart packages.

See also [Installation](../installation.md) and [Glossary](../concepts/glossary.md).

| Package | Path | Namespace / import | Production? |
| --- | --- | --- | --- |
| `agentools/sdk` | `php/` | `AgenTools\` | Yes. License `proprietary` |
| `agentools/platform-core` | `packages/agentools-core` | `AgenToolsPlatform\Core\` | Yes. PHP only |
| `agentools/platform-postgres` | `packages/agentools-postgres` | `AgenToolsPlatform\Postgres\` | Yes. PostgreSQL 18 |
| `agentools/platform-laravel` | `packages/agentools-laravel` | `AgenToolsPlatform\Laravel\` | Yes, inside a Laravel 12 app. No routes |
| `agentools/platform-model-adapter` | `packages/agentools-model-adapter` | `AgenToolsPlatform\ModelAdapter\` | Yes, when you call a model. Proposal-only |
| `agentools/platform-testing` | `packages/agentools-testing` | `AgenToolsPlatform\Testing\` | No. `extra.agentools.dev_only` |
| `agentools/bot` | `packages/agentools-bot` | `AgenTools\Bot\` | Optional starter bot runtime, SQLite store, Loqum voice/1 client |
| `agentools` | `dart/agentools` | `package:agentools/agentools.dart` | Yes. `publish_to: none` |
| `agentools_mcp_dart` | `dart/agentools_mcp_dart` | path dependency on `agentools` | Private pair. Same revision as core |
| `agentools-*` (Rust) | `rust/crates/*` | `agentools_core`, `agentools_store_sqlite`, `agentools_runtime`, `agentools_voice_loqum`, `agentools_bot`, `agentools_conformance` | Yes, internal workspace (`rust/rust-toolchain.toml`) |

## SDK versus platform

`agentools/sdk` is the protocol: descriptors, `ScenarioRunner`, `ConfirmationService`, `IdempotencyCoordinator`, `EventStore`, and the three `PdoPostgres*` stores.

`agentools/platform-core` is the server vocabulary: `ActionApplication`, `ExecutionContext`, `HostAuthorization`, `ModelTransport`, `HistorySource`, `SchedulePort`, `DisclosureDelivery`. It does not open a database connection. Its Composer requirement is PHP only.

`agentools/platform-postgres` implements the durable side of that vocabulary and installs one schema. See [PostgreSQL](../guides/postgres.md).

`agentools/platform-laravel` wires those objects into a scoped container. You still write the `HostBindings` constructor arguments. See [Laravel](../guides/laravel.md).

`agentools/platform-model-adapter` implements `ModelTransport` for HTTP. It depends on core, not on Laravel. See [Model adapter](../guides/model-adapter.md).

## What no package owns

| Concern | Where it lives |
| --- | --- |
| Authentication and authorization | Host. `HostAuthorization` and `AuthenticatedActorProvider` are ports |
| Business transactions | Host. Stores either commit their own unit or join a transaction you opened |
| History | `HistorySource` in your package |
| Delivery | `DisclosureDelivery` in your package |
| Schedules | `SchedulePort` in your package |
| Admin UI | Your package. `ActionRegistry::adminView` is the data |
| Public distribution | Not available. Do not add a registry badge |

## Dev autoload that is not a package

`AgenTools\TestKit\` and `AgenTools\Reference\` sit in `php/` under `autoload-dev`. They are not `agentools/platform-testing`. Production `composer install --no-dev` drops them.

Dart splits the same way: `agentools_testkit.dart` is a library in the core package, for tests, and is not a second published package.

## Requirements

| | |
| --- | --- |
| PHP | 8.4 and 8.5 |
| Dart | 3.13.7 |
| PostgreSQL | 18 for postgres and the durable SDK stores |
| Laravel | 12 for the Laravel package |
| Node.js | 26 only for `conformance/mcp` |

Protocol text: `spec/v1`. Fixtures: `fixtures/v1`. Platform text: `spec/platform/v1`. There is no upgrade from an older revision.
