---
title: Laravel
description: Explicit Laravel 12 registration. No discovery, no routes, no published config file.
---

# Laravel

`agentools/platform-laravel` composes the platform behind Laravel 12. It requires PHP 8.4 or 8.5 in these docs (Composer allows `>=8.3`), `agentools/platform-core`, `agentools/platform-postgres`, `agentools/platform-model-adapter`, and `agentools/sdk`.

The provider does not auto-discover. `composer.json` has no `extra.laravel.providers`. It registers no routes. Installing the package does not authenticate anyone.

See also [Installation](../getting-started/installation.md), [Configuration](../reference/configuration.md), and [PostgreSQL](postgres.md).

## Register the provider

Add `AgenToolsPlatform\Laravel\AgenToolsServiceProvider` to your providers list yourself.

On `register` it binds:

| Binding | Lifetime | Notes |
| --- | --- | --- |
| `LifecycleHealth` | singleton | Built immediately |
| `Scope` | scoped | Retires on request, job, and Octane events |
| `Executor` | scoped | One `execute` call |
| `HostBindings` | scoped | The default binding throws. You replace it |

The provider also registers `agentools:run`. Operation commands are a second provider.

## Bind HostBindings

`HostBindings` is constructed by your service provider. There is no default database, no default model, and no config file.

```php
$this->app->scoped(HostBindings::class, function (): HostBindings {
    return new HostBindings(
        $connection,
        $replayPdo,
        $schema,
        $hasher,
        $json,
        $authorization,
        $revisions,
        $registry,
        $policy,
        $schemas,
        $confirmation,
        $keys,
        $sealer,
        $clock,
        $transport,
        $budget,
        $guard,
        $payloads,
        $encrypted,
        $hostAdmission,
    );
});
```

The constructor parameters are the properties on `HostBindings`. Types are `Connection`, `PDO`, `string` schema, `CanonicalHasher`, `CanonicalJson`, `HostAuthorization`, `ContextRevision`, `ActionRegistry`, `ActionPolicy`, `InputSchemaValidator`, `ConfirmationAuthority`, `TokenKeyProvider`, `Sealer`, `Clock`, `ModelTransport`, `BudgetPort`, `InvocationGuard`, `InvocationPayloads`, `EncryptedPayloadStore`, and `HostAdmission`. Telemetry is optional.

`assertProduction` rejects testing doubles. A binding whose class name matches `Test`, `Testing`, `Fake`, `InMemory`, or `Scripted` throws. Implement production ports in your package.

Outside the `testing` environment, `assertEnvironment` calls `assertProduction`. The container flag `agentools.testing` is honored only when `env` is `testing`.

`HostBindings::PORTS` re-exposes a subset of those objects as scoped container entries. Resolve `HostBindings` from your provider. Do not resolve a port before the binding exists. The placeholder throws `LogicException` with the message `Register trusted scoped HostBindings in the host provider`.

## Execute

```php
use AgenToolsPlatform\Laravel\Managed\Entry;
use AgenToolsPlatform\Laravel\Managed\Executor;
use AgenToolsPlatform\Laravel\Managed\Input;

$receipt = $executor->execute(new Input($hostRef, Entry::DirectAction));
```

`Input` holds an opaque ref. The pattern is `[A-Za-z0-9][A-Za-z0-9._:/@-]{0,255}`. Identity, consent, and credentials stay in the host. They are not put on the job payload.

`Entry` cases are `managed`, `custom`, `raw`, `build`, `stream`, `voice`, `background`, and `direct-action`. The default is `managed`.

`Executor::execute` resolves a fresh `HostBindings`, resets it, runs `Composition::execute`, and clears the scope in `finally`. `LifecycleFailure` poisons the scope. A `ContractViolation` is rethrown with the same `ErrorCode`. Other throwables become `ContractViolation(ErrorCode::PolicyConflict)`.

Artisan:

```bash
php artisan agentools:run {input_ref}
```

`input_ref` is that same opaque handle.

## Operation commands

Register `AgenToolsPlatform\Laravel\Console\OperationsServiceProvider` only if you want operator commands. The comment on that class says you also bind scoped `Facade`, `Host`, and `RequestSource`.

Each command takes a trusted `operation_ref`. The default is a dry run. `--apply` mutates. `--limit` defaults to 50 and is bounded. `--after` is a metadata cursor.

| Command | Class |
| --- | --- |
| `agentools:doctor` | `Console\Doctor` |
| `agentools:inspect-run` | `Console\InspectRun` |
| `agentools:recover` | `Console\Recover` |
| `agentools:reconcile` | `Console\Reconcile` |
| `agentools:relay` | `Console\Relay` |
| `agentools:prune` | `Console\Prune` |

`Operations\Facade::execute` and `status` take an `Operations\Command`. They are not the Laravel facade alias. Nothing registers a global alias.

## What you still write

History (`HistorySource`), delivery (`DisclosureDelivery`), and schedules (`SchedulePort`) are not registered by this provider. An admin screen is not included. `ActionRegistry::adminView` can feed one. Implement those types in your package and pass them where your composition asks for them.

Octane listeners on the provider retire the scope and forget `Executor` and `Scope` on request, task, tick, and worker events. Do not store a `HostBindings` instance in a singleton.
