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
  and recorded in `conformance/reports/mcp-official/`; this is not an
  upstream MCP certification.

See [API.md](API.md).

`discoverTools()` reads every page in order, including an empty final page. It rejects a repeated cursor or more than 256 pages. Consume `snapshot.tools` directly. A successful discovery returns a null `nextCursor`.
