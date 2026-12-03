---
title: Dart SDK
description: The public Dart libraries and the run identities they accept.
---

# Dart SDK

Package `agentools`. Version `0.0.1`. `publish_to: none`. Use Dart 3.13.7. The constraint in `pubspec.yaml` is `sdk: ^3.11.0`.

Import `package:agentools/agentools.dart`. Do not import `package:agentools/src/...`. The class list is `dart/agentools/API.md`.

See also [PHP SDK](php-sdk.md), [Installation](../installation.md), and [Testing](testing.md).

## Libraries

| Library | Use |
| --- | --- |
| `package:agentools/agentools.dart` | Protocol core. Scenarios, tools, confirmation, idempotency, journal, errors |
| `package:agentools/agentools_testkit.dart` | `FixedClock`, `InMemory*`, `StaticTokenKeyProvider`. Tests only |
| `package:agentools/platform_models.dart` | `ModelRequest`, `ModelResponse`, `ModelEvent`, and the async model port |
| `package:agentools/platform_usage.dart` | Usage values. Separate from the core barrel |

Core never imports the testkit. Do not construct a production object that defaults to an in-memory store.

`platform_models.dart` is optional. Await `LlmPort.respond` to obtain its legacy map result. The model port does not execute tools. The contract text is `spec/platform/v1/models/transport.md`.

## Scenario run

`ScenarioRunner.run` takes the scenario, the context, a `ToolPort`, and an optional `IdempotencyKey`. Omit the key and the runner mints an id.

`ScenarioRunner.runWithId` takes a named `runId` when you already persisted one. An empty id throws `ArgumentError`.

```dart
import 'package:agentools/agentools.dart';

final class SlotTools implements ToolPort {
  @override
  Future<ToolExecutionResult> call(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    return ToolExecutionResult.success({'reservation_id': tool});
  }
}

final result = await ScenarioRunner().run(
  {
    'scenario_id': 'pay',
    'spec_rev': 'v1',
    'steps': [
      {'id': 'one', 'tool': 'one', 'input_map': <String, dynamic>{}},
    ],
  },
  <String, dynamic>{},
  SlotTools(),
  IdempotencyKey('at1:run-0001-abcdef'),
);
```

The same `spec_rev` rule as PHP applies. This checkout accepts `v1`.

`IdempotencyCoordinator.call` is the fenced `ToolPort`. Pair it with `SqlIdempotencyStore` in production.

## SQL stores

`SqlEventStore`, `SqlIdempotencyStore`, and `SqlConfirmationTokenStore` are in the core library. Each requires an executor you inject. The package does not open PostgreSQL by itself. The `postgres` pub dependency is a dev dependency of this package, for its own tests.

When migrating synchronous adapters, change each I/O override from `T` to `Future<T>` and complete it after the write or read finishes. Await scenario runs, confirmation, tool calls, probes, journal appends and audit exports, including in error handlers and tests. The reducer, canonicalizer, expression evaluator and token envelope retain synchronous signatures.

Implement `SqlExecutor.execute` using the driver's asynchronous query API. Event appends require `TransactionalSqlExecutor.transaction`. Pass a transaction-scoped session to the callback, await it, commit on success and roll back on error. With package:postgres, implement this method using `connection.runTx`. The SDK integration test exercises all three SQL stores and a loopback HTTP tool through the public package.

Apply the v1 schema before you point an executor at it. PostgreSQL 18. See [PostgreSQL](postgres.md).

## MCP companion

`agentools_mcp_dart` is a second package. Its pubspec depends on `agentools` by path (`../agentools`). Ship them from the same revision. Official scenario checks go through `conformance/mcp` and need Node.js 26. That run is not an upstream certification, and it is not required to use the core library.

## Analyze

```bash
cd dart/agentools
dart pub get
dart analyze --fatal-infos
dart test
```
