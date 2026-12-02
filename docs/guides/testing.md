---
title: Testing
description: Test doubles live in testkit and platform-testing. Production bindings reject them.
---

# Testing

In-memory stores are for tests. Production constructors must not default to them. `HostBindings::assertProduction` rejects a service whose class name matches `Test`, `Testing`, `Fake`, `InMemory`, or `Scripted`.

See also [PHP SDK](php-sdk.md), [Dart SDK](dart-sdk.md), and [Laravel](laravel.md).

## PHP protocol testkit

`AgenTools\TestKit\` is `autoload-dev` of `agentools/sdk`. It is omitted from the production archive.

| Class | Port |
| --- | --- |
| `InMemoryDeduplicationStore` | `IdempotencyStore` |
| `InMemoryEventStore` | `EventStore` |
| `InMemoryConfirmationTokenStore` | `ConfirmationTokenStore` |
| `InMemorySessionStore` | `SessionStore` |
| `InMemoryEventLog` | `EventLog` |

`FixedClock` and `StaticTokenKeyProvider` are the other doubles named by `php/API.md`.

A PHPUnit test in this repository can construct them. An application installed with `--no-dev` cannot. Do not copy the classes into `src/`.

The quick-start coordinator shows `InMemoryDeduplicationStore` for that reason. Replace it with `PdoPostgresIdempotencyStore` outside tests.

## Dart testkit

Import `package:agentools/agentools_testkit.dart` from tests only. It exports `FixedClock`, the `InMemory*` stores, and `StaticTokenKeyProvider`. `package:agentools/agentools.dart` does not export them.

## Platform testing package

`agentools/platform-testing` is `dev_only` in its Composer extra. Require it in `require-dev`. Namespace `AgenToolsPlatform\Testing\`.

It depends on `agentools/platform-core`. It is not a dependency of `agentools/platform-laravel`.

Doubles you can construct in a test:

| Type | Role |
| --- | --- |
| `ScriptedActionPolicy` | Implements `ActionPolicy`. `set` installs an `ActionAccess` for one tenant. `reset` clears it |
| `RepeatableScheduler` | Runs closures in an order you list. No threads and no sleeps |
| `Failpoints` | Arms a `FaultPoint` and throws `InjectedFault` on that hit |
| `Composition\FakeHistory` | Implements `ContextAccess` over an `ExternalState`. Not `HistorySource` |

`FaultPoint` cases are `before_commit`, `after_commit`, `before_external`, `after_external`, `before_disclosure`, and `after_disclosure`.

```php
use AgenToolsPlatform\Testing\Failpoints;
use AgenToolsPlatform\Testing\FaultPoint;
use AgenToolsPlatform\Testing\RepeatableScheduler;

$faults = new Failpoints();
$faults->arm(FaultPoint::BeforeCommit);

$scheduler = new RepeatableScheduler();
$scheduler->add('writer', [function () use ($faults): void {
    $faults->hit(FaultPoint::BeforeCommit);
}]);
```

`arm` rejects an occurrence below 1 and a repeated point. `hit` throws `InjectedFault` when the remaining count reaches zero. `assertConsumed` fails the test if an armed point never fired.

`RepeatableScheduler::run` requires every step of every task exactly as many times as that task has steps. An unknown name throws `InvalidArgumentException`. `trace` returns the names in the order they ran.

`ScriptedActionPolicy::current` returns an empty `ActionAccess` when you did not `set` that tenant. The registry still intersects that access with the definition. The script does not bypass `ActionRegistry`.

`FakeHistory` is a stand-in for context blocks in tests. Your production history port is `HistorySource`, and you write it.

## Laravel tests

Set the application environment to `testing` before you bind doubles into `HostBindings`. If the container has `agentools.testing` set to true and `env` is anything else, `assertEnvironment` throws `LogicException`.

If `agentools.testing` is not true, `assertEnvironment` calls `assertProduction` and the doubles are refused.

Operation commands default to a dry run. Pass `--apply` only in a test that intends to mutate.

## Conformance

Protocol fixtures for this line are `fixtures/v1`. The platform contract is `spec/platform/v1`. The MCP conformance runner under `conformance/mcp` needs Node.js 26 and is not part of the library testkit. A green runner is not an upstream MCP certification.
