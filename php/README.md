# AgenTools PHP SDK

`agentools/sdk` implements AgenTools protocol revision **v1** for PHP 8.4+:
tool descriptors, `ScenarioRunner`, `ConfirmationService`,
`IdempotencyCoordinator`, `EventStore` and durable PostgreSQL stores
(`PdoPostgres*`). It is a contracts library, not a framework integration;
Laravel composition lives in `packages/agentools-laravel`.

## Install

From a consuming project, add a path or VCS repository and require
`agentools/sdk` at `dev-main`; see [installation](../docs/user/installation.md).

## Develop

```bash
composer install --working-dir=php
composer test --working-dir=php
composer analyse --working-dir=php
```

PostgreSQL tests skip unless an isolated test database is configured; see
[testing](../docs/developer/testing.md#postgresql-test-database).

`AgenTools\TestKit\` and `AgenTools\Reference\` are development autoload
only and are excluded from the Composer archive. In-memory stores are for
tests; use the `PdoPostgres*` stores when replay protection, lease fencing or
event collision handling must hold across processes.

## API

[API.md](API.md) lists the public surface; stability levels are in
`api/package-surface-v1.json`. Usage: [PHP SDK guide](../docs/user/guides/php-sdk.md).
