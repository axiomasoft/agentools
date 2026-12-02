# Dart SDK API

Package `agentools` exposes two public libraries. Files under `lib/src` are
implementation and are not a consumer contract.

## Supported entry

`package:agentools/agentools.dart` is the supported core barrel. Consumers
should depend on:

- ports under the contracts export
- `ConfirmationService`, `IdempotencyCoordinator`, `EventStore` and the value
  objects those facades require
- optional SQL adapters (`SqlEventStore`, `SqlIdempotencyStore`,
  `SqlConfirmationTokenStore`) when an executor is injected

Exact identities and tiers live in `api/package-surface-v1.json`. Reachability
is not a stability promise; `stable` requires a production consumer and a
behavioural test.

## MCP results and remote tasks

`McpTransport.invokeTool` returns the sealed `McpToolCallResult`. An
exhaustive switch handles three outcomes.

| Type | How to handle it |
| --- | --- |
| `McpToolCompleted` | Read `isError`, `content` and optional `structuredContent`. |
| `McpToolInputRequired` | Answer `inputRequests` and pass the supplied `requestState` to the retry. |
| `McpToolTaskCreated` | Keep `taskId` and poll the task for its current status. |

Task snapshots and task ports use `RemoteTaskStatus`. Use
`RemoteTaskStatus.tryParse` at a wire boundary. An unknown value returns
`null`, which `LongOperationCoordinator.observeTaskStatus` ignores.

## Payload sizes

Both SDKs admit up to 262144 UTF-8 bytes for the complete tool arguments object,
1048576 for the result or structured error, and 2097152 for a single event
envelope. These sizes include JSON quoting and escaping in canonical form.
An audit field name or string value may contain up to 1024 decoded UTF-8 bytes.
A budget failure includes the limit and observed size. If the result exceeds
the limit after execution, the idempotency coordinator stores that failure
and replays it on subsequent calls with the same key.

## Development contour

`package:agentools/agentools_testkit.dart` is the only supported test-double
entrypoint (`FixedClock`, `InMemory*`, `StaticTokenKeyProvider`). Core never
imports it. Production constructors must not default to in-memory stores.

## Not supported

- Importing `package:agentools/src/...`
- Importing testkit types from `package:agentools/agentools.dart`
- Treating every `lib/src` type as SemVer-stable
- Installation from pub.dev (the package is not published)


### October 2026 corrections

`ScenarioRunner.runWithId` accepts an optional persisted run identity (`runId`; named in
Dart, fourth argument in PHP). Reusing it preserves step/compensation keys; omitting
it creates a fresh run. `ActionReducer` and `JournalAppender` default to `v1`. `ActionJournal` infers
revision from its first event. Audit persistence rejects nested arbitrary data and
unsafe numeric amounts; Dart value-object validation also runs without assertions.

`ScenarioRunner.run(scenario, context, tools, runKey)` preserves the existing
`IdempotencyKey` derivation from main. Omit the key for an independent invocation.
Use `runWithId(..., runId: ...)` for the shared JCS identity scheme.


### Additive model values

`package:agentools/platform_models.dart` exposes typed ModelRequest, ModelResponse,
ModelEvent, capability evidence and a proposal-only async ModelTransport. It is a
separate optional import. Existing synchronous LlmPort.respond and ToolPort-based
ScenarioRunner stay unchanged; asynchronous results are never cast to respond.
See [transport contract](../../spec/platform/v1/models/transport.md) and its shared
PHP/Dart fixtures. This API alone proves no provider support or durable loop.
