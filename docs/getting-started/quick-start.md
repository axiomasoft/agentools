---
title: Quick start
description: Run one linear scenario through ToolPort, then see where actions, confirmation, and the journal start.
---

# Quick start

This page uses the PHP SDK only. Install `agentools/sdk` first. See [Installation](installation.md).

The runner does not check who the caller is. Your host does that before `run`.

## 1. Implement ToolPort

`ToolPort::call` receives the tool name, the arguments, and the idempotency key the runner derived. Return `ToolExecutionResult`. Do not throw for a business failure. `ScenarioRunner` treats a thrown error as a technical failure.

```php
use AgenTools\Contracts\ToolPort;
use AgenTools\Error\ToolError;
use AgenTools\Error\ToolExecutionResult;

final class SlotTools implements ToolPort
{
    public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
    {
        if ($tool === 'fail') {
            return ToolExecutionResult::failure(new ToolError(
                'demo.validation.failed',
                'validation',
                false,
                'failed',
            ));
        }

        return ToolExecutionResult::success(['reservation_id' => $tool]);
    }
}
```

`ToolError` codes must match `<vendor>.<category>.<slug>`, and the middle label must equal `category`.

## 2. Run a scenario

The step list is linear. At most 64 steps. `spec_rev` must be `2026-09` for this checkout's runner. Reuse the same `IdempotencyKey` when the same run must present the same step keys. A new key is a new intent.

```php
use AgenTools\Idempotency\IdempotencyKey;
use AgenTools\Scenario\ScenarioOutcome;
use AgenTools\Scenario\ScenarioRunner;

$scenario = [
    'scenario_id' => 'pay',
    'spec_rev' => '2026-09',
    'steps' => [
        [
            'id' => 'one',
            'tool' => 'one',
            'input_map' => [],
            'compensate' => ['tool' => 'undo-one', 'input_map' => []],
        ],
        [
            'id' => 'two',
            'tool' => 'two',
            'input_map' => [],
            'compensate' => ['tool' => 'undo-two', 'input_map' => []],
        ],
        [
            'id' => 'send',
            'tool' => 'fail',
            'input_map' => [],
            'on_semantic_fail' => ['action' => 'abort'],
        ],
    ],
];

$result = (new ScenarioRunner())->run(
    $scenario,
    [],
    new SlotTools(),
    new IdempotencyKey('at1:run-0001-abcdef'),
);

$result->outcome === ScenarioOutcome::Compensated; // undo-two, then undo-one
```

Do not pass both an `IdempotencyKey` and `runId`. PHP rejects that pair. Omit the key and the runner creates a fresh run identity.

The same call in Dart is `ScenarioRunner().run` with an `IdempotencyKey`, or `runWithId` when you already persisted a run id. See [Dart SDK](../guides/dart-sdk.md).

## 3. Put a fence in front of the tool

For a write, wrap the port with `IdempotencyCoordinator`. The catalog says how the tool behaves if the lease is lost. The snippet below is the test double. Production passes `PdoPostgresIdempotencyStore`, not the in-memory store.

```php
use AgenTools\Idempotency\IdempotencyCoordinator;
use AgenTools\Idempotency\ToolIdempotencyCapability;
use AgenTools\Idempotency\ToolIdempotencyCatalog;
use AgenTools\Schema\Canonicalizer;
use AgenTools\TestKit\InMemoryDeduplicationStore;
use AgenTools\Idempotency\DeduplicationPolicy;

$coordinator = new IdempotencyCoordinator(
    new InMemoryDeduplicationStore(new DeduplicationPolicy(
        new DateInterval('P1D'),
        new DateInterval('PT0S'),
        new DateInterval('PT0S'),
    )),
    new ToolIdempotencyCatalog(
        ['one' => ToolIdempotencyCapability::NativeKey],
        ['one' => 'write'],
    ),
    new SlotTools(),
    new Canonicalizer(),
    'tenant-1',
    'action-1',
);
```

`InMemoryDeduplicationStore` is `autoload-dev`. A production archive cannot load it. See [Actions and idempotency](../concepts/actions-and-idempotency.md) and [Testing](../guides/testing.md).

## 4. Where the rest of the path is

| You need | Read |
| --- | --- |
| A descriptor and compensation rules | [Tools and scenarios](../concepts/tools-and-scenarios.md) |
| A direct action, not a scenario step | [Actions and idempotency](../concepts/actions-and-idempotency.md) |
| A human confirm before the write | [Confirmation](../concepts/confirmation.md) |
| A durable journal | [Events](../concepts/events.md) |
| Laravel wiring | [Laravel](../guides/laravel.md) |

Exactly-once external side effects are not promised. If the effect cannot be retried safely, say so in the idempotency catalog and make the host check its own outcome.
