# Dart SDK API

Package `agentools` exposes core, testkit, platform model and platform usage libraries. Files under `lib/src` are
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


## Scenario identity and event revisions

Pass a persisted `runId` to `ScenarioRunner.runWithId` to derive stable step
and compensation keys using the shared JCS scheme. Omit it for an independent
run. Pass an `IdempotencyKey` as the fourth argument to `ScenarioRunner.run`
to use length-prefixed key derivation.

`ActionReducer` and `JournalAppender` default to `v1`. `ActionJournal` checks
each event's declared revision before folding it. Audit persistence validates
field types and numeric amounts at runtime.

## Platform libraries

`package:agentools/platform_usage.dart` exposes the usage and admission values.

`package:agentools/platform_models.dart` exposes typed ModelRequest, ModelResponse,
ModelEvent, capability evidence and a proposal-only async ModelTransport. It is a
separate optional import. `LlmPort.respond` asynchronously returns its legacy result map.
Await `ScenarioRunner.run` and `ToolPort.call` for their execution results.
See [transport contract](../../spec/platform/v1/models/transport.md) and its shared
PHP/Dart fixtures. This API alone proves no provider support or durable loop.

For journal writes, migrate string kind literals to `ActionEventKind` members, for example `await journal.append(ActionEventKind.actionStarted)`. Parse stored or extension values with `JournalEventKind.fromWire(value)`. Use `event.kind.wire` when serializing custom projections. Upcasters can recognize extension kinds and return a core kind before reduction. Stored names and journal hashes retain their wire representation.
