# Dart MCP companion API

Package `agentools_mcp_dart` is an optional transport adapter. It is not part
of the Dart core package.

## Supported entry

`package:agentools_mcp_dart/agentools_mcp_dart.dart` exports:

- `McpDartTransport` (`stable` tier)
- Stateless Streamable HTTP MCP 2026-07-28 guard & dispatcher (`advanced` tier):
  `StatelessMcpProtocol`, `StatelessHttpHeaderGuard`, `StatelessHttpHeaderValidation`,
  `StatelessHttpResponse`, `ForbiddenContextArgumentGuard`, `DescriptorPolicyHook`,
  `StatelessMcpDispatcher`, `StatelessMcpServerProfile`, `StatelessMcpValidationException`
- MRTR state sealing (`advanced` tier):
  `StateSealerPort`, `ChaCha20Poly1305StateSealer` (RFC 8439 constant-time Poly1305),
  `MrtrStateSealer`, `MrtrCallerContext`, `MrtrStateContext`, `MrtrPendingState`,
  `MrtrStateFailureKind`, `MrtrStateSealException`

The companion imports only supported `package:agentools/agentools.dart`
libraries. It must not import `package:agentools/src/...`.

Core `agentools` has no `mcp_dart` or Flutter dependency. The companion's path
dependency means core and companion must come from the same checkout.

## Not supported

- Importing core `lib/src`
- Treating this package as required for PHP or pure-Dart core consumers
- Installation from pub.dev (the package is not published)
