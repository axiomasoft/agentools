---
title: Installation
description: Install AgenTools from a reviewed checkout.
---

# Installation

AgenTools uses a proprietary license. Install from a reviewed checkout or a staged archive whose digest you trust. Packages are distributed outside Packagist and pub.dev.

A successful install does not configure host authority, persistence, credentials, or routes. You still own authentication, authorization, and transactions.

## Requirements

| Requirement | Constraint |
| --- | --- |
| PHP | 8.4 or 8.5. Composer constraints allow `>=8.4`. |
| Dart | 3.13.7. The pubspec constraint is `sdk: ^3.11.0`, with `publish_to: none`. |
| Rust | 1.99.1 (pinned in `rust/rust-toolchain.toml`) for the Rust workspace under `rust/`. |
| PostgreSQL | 18 when you use `agentools/platform-postgres` or the `PdoPostgres*` / `Sql*` stores |
| Laravel | 12 (`laravel/framework: ^12.0`) for `agentools/platform-laravel` only |
| Extensions | `ext-mbstring` for the SDK. `ext-pdo` and `ext-pdo_pgsql` for PostgreSQL. `ext-pdo_sqlite` for `agentools/bot`. `ext-curl` and `ext-json` for the model adapter and HTTP/SSE transports. `ext-sodium` only if you use `FileEncryptedPayloadStore`. |
| Node.js | 26, and only for the MCP conformance runner under `conformance/mcp`. The PHP and Dart SDKs do not need Node. |

## PHP packages

Repositories declared inside a dependency are not inherited. The consuming project's root `composer.json` must list every private package it needs, including transitive ones, at `dev-main`. Pin the revisions you reviewed, then commit the lock file.

Path install from a sibling checkout:

```json
{
  "repositories": [
    { "type": "path", "url": "../agentools/php", "options": { "versions": { "agentools/sdk": "dev-main" } } },
    { "type": "path", "url": "../agentools/packages/agentools-core", "options": { "versions": { "agentools/platform-core": "dev-main" } } },
    { "type": "path", "url": "../agentools/packages/agentools-postgres", "options": { "versions": { "agentools/platform-postgres": "dev-main" } } },
    { "type": "path", "url": "../agentools/packages/agentools-model-adapter", "options": { "versions": { "agentools/platform-model-adapter": "dev-main" } } },
    { "type": "path", "url": "../agentools/packages/agentools-laravel", "options": { "versions": { "agentools/platform-laravel": "dev-main" } } }
  ],
  "require": {
    "php": "^8.4",
    "agentools/sdk": "dev-main",
    "agentools/platform-core": "dev-main",
    "agentools/platform-postgres": "dev-main",
    "agentools/platform-model-adapter": "dev-main",
    "agentools/platform-laravel": "dev-main"
  }
}
```

Require only the packages you use. `agentools/sdk` alone is enough for scenarios, confirmation, idempotency, and the event-store port. Laravel composition also requires core, postgres, the model adapter, and the SDK, because that is the closure in `packages/agentools-laravel/composer.json`.

For a checkout obtained through Git, pin the checkout to the reviewed commit and use the package subdirectories as Composer path repositories.

`agentools/platform-testing` is dev-only. Put it in `require-dev` when you want the fakes. Do not install it in production.

From the consumer root:

```bash
composer install --no-dev
```

Production SDK autoload is `AgenTools\` → `php/src` only. `composer install --no-dev --classmap-authoritative` does not load `AgenTools\TestKit\`, `AgenTools\Reference\`, or `AgenTools\Tests\`.

In this checkout, without publishing:

```bash
composer install --working-dir=php --no-dev --classmap-authoritative
```

Development of the SDK itself:

```bash
composer install --working-dir=php
composer test --working-dir=php
composer analyse --working-dir=php
```

## Durable stores

In-memory stores are for tests. When replay, fencing, or journal durability matters, construct the PostgreSQL adapters and apply the v1 schema once. See [PostgreSQL](guides/postgres.md).

`php/composer.json` suggests `ext-pdo_pgsql` for `PdoPostgresConfirmationTokenStore`, `PdoPostgresIdempotencyStore`, and `PdoPostgresEventStore`.

## Dart

Consumers depend on `package:agentools/agentools.dart` only. Do not import `lib/src`.

```yaml
dependencies:
  agentools:
    path: ../agentools/dart/agentools
```

There is no pub.dev package. A private Git dependency must stay on the same revision you reviewed.

From the checkout:

```bash
cd dart/agentools
dart pub get
dart analyze --fatal-infos
dart test
```

## Dart MCP companion

`agentools_mcp_dart` depends on core with `path: ../agentools`. Install both from the same build. It is not an upstream MCP certification.

```bash
cd dart/agentools_mcp_dart
dart pub get
dart analyze --fatal-infos
dart test
```

Node.js 26 is used only when you run the conformance runner in `conformance/mcp`. That runner is not a runtime dependency of either SDK.

## What install does not do

- It does not create the PostgreSQL schema. You install that schema once. There is no upgrade from an older revision.
- It does not register Laravel routes or auto-discover a provider. See [Laravel](guides/laravel.md).
- It does not authenticate users or open your business transaction.

Next: [Quick start](quick-start.md). Package names are listed again in [Packages](reference/packages.md).
