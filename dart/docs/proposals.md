# Dart SDK: proposals

Changes that are too large or too cross-cutting for a cleanup branch. Each
entry names the problem, the evidence and a direction. None of them is
implemented yet.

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
