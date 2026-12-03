---
title: Tools and scenarios
description: ToolPort, ToolDescriptor, and the linear ScenarioRunner.
---

# Tools and scenarios

A tool call is one `ToolPort::call`. A scenario is an ordered list of those calls. The runner does not search, loop, or jump.

See also [Quick start](../quick-start.md), [Actions and idempotency](actions-and-idempotency.md), and [Glossary](glossary.md).

## ToolPort

```php
namespace AgenTools\Contracts;

interface ToolPort
{
    /** @param array<string, mixed> $arguments */
    public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult;
}
```

The idempotency key is not derived from the arguments. `ScenarioRunner` derives a step key from the run identity, the scenario id, the step id, and the phase (`execute` or `compensate`). Your port must pass that key through to any fenced write.

`ToolExecutionResult::success` carries an array. `ToolExecutionResult::failure` carries a `ToolError`. A result contains exactly one of those.

`LlmPort::respond` is a separate port. `ScenarioRunner` accepts a `ToolPort`. It does not call a model.

## ToolDescriptor

A descriptor is the published card for a tool. The name matches `^[a-z][a-z0-9]*(_[a-z0-9]+)+$` and is at most 64 characters. The description is four lines: `Purpose`, `Call when`, `Required arguments`, `Example`.

Annotations are all four booleans. For `side_effect` `read`, `readOnlyHint` is true and `destructiveHint` is false. For `draft` and `write`, both are false. For `irreversible`, `readOnlyHint` is false and `destructiveHint` is true.

```php
use AgenTools\Tool\ActionProfile;
use AgenTools\Tool\ToolAnnotations;
use AgenTools\Tool\ToolDescriptor;

$descriptor = new ToolDescriptor(
    name: 'reserve_slot',
    description: "Purpose: Reserve one named slot.\nCall when: The caller asks to hold a slot.\nRequired arguments: slot_id.\nExample: reserve_slot slot_id=desk-4",
    inputSchema: [
        'type' => 'object',
        'properties' => ['slot_id' => ['type' => 'string']],
        'required' => ['slot_id'],
    ],
    actionProfile: new ActionProfile(
        sideEffect: 'write',
        confirmation: 'confirm',
        idempotentCommit: true,
    ),
    annotations: new ToolAnnotations(
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
    ),
);
```

`ActionProfile` lives in `_meta["dev.agentools/action"]`. `side_effect` `read` and `draft` do not require confirmation. Every other core side effect does. `confirmation: 'none'` cannot weaken that rule.

`DescriptorDigest::for($descriptor, $canonicalizer)` is the digest confirmation stores. If the descriptor changes before commit, commit raises `DescriptorDrift`.

## Scenario document

`ScenarioRunner::run` requires:

| Field | Rule |
| --- | --- |
| `scenario_id` | Non-empty string |
| `spec_rev` | `v1` |
| `steps` | A list of at most 64 objects |
| `steps[].id` | Unique |
| `steps[].tool` | String passed to `ToolPort` |
| `steps[].input_map` | Optional. Values may reference context and earlier step results through the expression evaluator |
| `steps[].when` | Optional. Must evaluate to a boolean. A false step is skipped |
| `steps[].compensate` | Optional `{tool, input_map}` recorded only after the step succeeds |
| `steps[].on_semantic_fail.action` | `abort` or `continue` |
| `steps[].on_technical_fail.action` | `abort` or `continue` |

`run` returns a `ScenarioResult`:

| `ScenarioOutcome` | Meaning |
| --- | --- |
| `Completed` | The remaining steps finished. A `continue` step leaves no entry in `stepResults`. |
| `Failed` | A step failed and no compensation was required, or compensation was not started |
| `Compensated` | Later failure; successful compensations ran in reverse and each returned success |
| `CompensationFailed` | A compensation returned an error or threw. `stoppedAtStepId` is that step |

Compensation is not a second scenario. It uses the same run identity so the compensation key stays stable across a retry of that run.

Pass `runId` only when you do not also pass a run key. Reuse a persisted run id when you want the same step keys. Omit both and the runner mints a new identity. Persist that identity before the first side effect if you need to retry.

Dart names the same split: `run(..., IdempotencyKey?)` and `runWithId(..., runId:)`. Do not cast one into the other.

## What the runner will not do

- It will not authorize the caller.
- It will not open a database transaction around the whole scenario.
- It will not execute tools from a model callback. A model transport that returns proposals does not call `ToolPort`. See [Model adapter](../guides/model-adapter.md).

Scenario equality accepts scalar values and null. Comparing a list or object with `==` or `!=` raises an expression type error. Migrate collection comparisons to explicit fields such as `$ctx.previous.id == $ctx.current.id`, or supply a boolean computed by the host.
