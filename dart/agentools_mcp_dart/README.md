# agentools_mcp_dart

MCP transport for the Dart AgenTools SDK. It implements the core
`McpTransport` port on top of `mcp_dart` and depends on `agentools` through
`path: ../agentools`, so both must come from the same checkout.

## Develop

```bash
dart pub get
dart analyze --fatal-infos
dart test
```

## Boundary

- Confirmation, idempotency and event-store semantics stay in the core SDK.
- Official MCP scenario compatibility is measured by `conformance/mcp/bin/run`
  and recorded in `out/evidence/conformance/mcp-official/`; this is not an
  upstream MCP certification.

See [API.md](API.md).

`discoverTools()` reads every page in order, including an empty final page. It rejects a repeated cursor or more than 256 pages. Consume `snapshot.tools` directly. A successful discovery returns a null `nextCursor`.

Catch the core `McpTransportException` subtypes when migrating error handlers. Timeouts use `McpTransportTimeout`, closed connections use `McpTransportClosed`, endpoint failures use `McpTransportUnavailable`, and malformed responses use `McpTransportMalformedResult`. Inspect `McpTransportProtocolError.code` for JSON-RPC errors.

Supply an optional `McpCancellationToken` to `invokeTool`, `resumeClarification` or `fetchTaskState`. Calling `cancel()` aborts pending requests using that token and future requests with the same token fail with `McpTransportCancelled`. Add the named `cancellation` parameter to custom transports. Cancelling an HTTP request does not undo a tool's external effect.
