# Dart SDK: proposals

Changes that are too large or too cross-cutting for a cleanup branch. Each
entry names the problem, the evidence and a direction. None of them is
implemented yet.

## 1. Asynchronous ports

**Problem.** Every port the core calls is synchronous: `SqlExecutor.execute`,
`ToolPort.call`, `IdempotencyStore`, `ConfirmationTokenStore`, `EventStore`,
`ExternalEffectProbe`. In Dart, network and database I/O is only available
as `Future`s; `package:postgres` and `package:http` have no blocking API.
So a production runtime cannot back `SqlEventStore`, `SqlIdempotencyStore`
or `SqlConfirmationTokenStore` with a real Postgres connection, and a
`ToolPort` cannot call a remote tool. The SQL stores are exercised only
with scripted executors; the Postgres scenarios run through a separate
async worker in `test/adversarial/storage_worker.dart`.

**Direction.** Make the I/O ports return `Future`s (`Future<SqlQueryResult>`,
`Future<ToolExecutionResult>`, and so on) and make the coordinators and
services `async`. Keep the pure parts (reducer, canonicalizer, token
envelope, expression evaluator) synchronous. The PHP SDK keeps its
synchronous shape; parity is about observable results, which do not change.
This is a breaking change for every port implementer and needs its own
branch with conformance re-run.

## 2. Transport errors owned by core

**Problem.** `McpDartTransport` surfaces mcp_dart types on failure:
`McpError` (including `ErrorCode.requestTimeout`), `StateError` when not
connected, `FormatException` for malformed results. A core consumer that
only depends on the `McpTransport` port must import mcp_dart to tell a
timeout from a protocol error.

**Direction.** Add a sealed `McpTransportException` to core
(`McpTransportTimeout`, `McpTransportProtocolError` with the JSON-RPC
code, `McpTransportClosed`, `McpTransportMalformedResult`) and map to it in
the companion. Document on each `McpTransport` method which subtypes it
throws.

## 3. Cancellation through `McpTransport`

**Problem.** The port has no way to cancel an in-flight `tools/call` or
`tasks/get`. The companion now has a per-request timeout, but a caller that
learns it no longer needs the answer (user abort, cooperative cancellation
recorded in the journal) has to wait for it.

**Direction.** Accept an optional cancellation token on `invokeTool`,
`resumeClarification` and `fetchTaskState`, and map it to mcp_dart's
`AbortSignal` in the companion. The 2026-07-28 transport already cancels
the HTTP request stream when a request is aborted.

## 4. Tool list pagination

**Problem.** `discoverTools` returns the first `tools/list` page and its
`nextCursor`, but the port has no call that takes a cursor, so a server
with more than one page of tools cannot be read in full through the port.

**Direction.** Add `listTools({String? cursor})` to `McpTransport`, or let
`discoverTools` follow cursors up to a documented bound.

## 5. Typed journal event kinds

**Problem.** `ActionEvent.kind`, `JournalAppender.append` and the reducer
use string literals (`'action_created'`, `'task_bound'`, ...); the reducer
keeps its own `_knownKinds` set. A typo compiles and is caught only when
the reducer rejects the event.

**Direction.** An `ActionEventKind` enum with wire values for the core
kinds, plus an explicit path for kinds introduced by upcasters, so that
appenders use the enum and the stored format stays a string.

## 6. Bounded canonicalization depth

**Problem.** `Canonicalizer` recurses without a depth limit. Dart's JSON
decoder accepts deeply nested input, so a hostile MCP server can send a
result that overflows the stack during the payload-size check. The
`StackOverflowError` is caught and rethrown as `CanonicalizationException`,
so the call fails rather than crashing, but only after the overflow.

**Direction.** Reject nesting deeper than a published limit (PHP's
`json_decode` default is 512) before recursing, with the same error code in
both SDKs.

## 7. Equality of collections in scenario expressions

**Problem.** The expression schema (section 3) defines `==` for strings,
numbers, booleans and `null` only. For two lists or maps Dart compares
identity, so `$ctx.a == $ctx.b` is `false` for equal content, while PHP's
`===` compares structure and returns `true`.

**Direction.** Decide in the spec whether comparing collections is a type
error, always `false`, or structural, and add a vector for it.

## 8. Formatting check

**Problem.** Several files are not in `dart format` output for the current
SDK (`conformance/adapter.dart`, `lib/src/persistence/in_memory_event_log.dart`,
`test/adversarial/adversarial_corpus_test.dart`,
`test/adversarial/eval_case.dart`, `test/identity/extension_identity_test.dart`),
and CI does not run `dart format --set-exit-if-changed`.

**Direction.** Format those files once and add the check to the Dart CI
lane, together with the CI rework.
