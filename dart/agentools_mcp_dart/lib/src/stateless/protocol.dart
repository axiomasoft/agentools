/// Stateless Streamable HTTP MCP `2026-07-28` wire constants.
abstract final class StatelessMcpProtocol {
  static const version2026 = '2026-07-28';
  static const version2025 = '2025-11-25';
  static const supportedVersions = <String>[version2026, version2025];

  static const headerProtocolVersion = 'MCP-Protocol-Version';
  static const headerMethod = 'Mcp-Method';
  static const headerName = 'Mcp-Name';
  static const headerSessionId = 'Mcp-Session-Id';

  static const errorHeaderMismatch = -32020;
  static const errorUnsupportedProtocolVersion = -32022;
  static const errorInvalidParams = -32602;
  static const errorMethodNotFound = -32601;
  static const errorInvalidRequest = -32600;
  static const errorInternalError = -32603;
}

/// Structured HTTP + JSON-RPC response produced by the stateless MCP profile.
final class StatelessHttpResponse {
  StatelessHttpResponse({
    required this.statusCode,
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) : headers = Map.unmodifiable(headers),
       body = Map.unmodifiable(body) {
    for (final entry in headers.entries) {
      if (_containsCtl(entry.key) || _containsCtl(entry.value)) {
        throw ArgumentError(
          'HTTP response headers must not contain CR, LF, or NUL bytes.',
        );
      }
      if (entry.key.toLowerCase() ==
          StatelessMcpProtocol.headerSessionId.toLowerCase()) {
        throw StateError(
          'Stateless MCP responses must never emit Mcp-Session-Id.',
        );
      }
    }
  }

  final int statusCode;
  final Map<String, String> headers;
  final Map<String, Object?> body;

  static bool _containsCtl(String value) =>
      value.contains('\r') || value.contains('\n') || value.contains('\x00');
}

/// Result of validating stateless MCP routing and protocol headers before
/// entering any dispatcher.
final class StatelessHttpHeaderValidation {
  const StatelessHttpHeaderValidation.ok({
    required this.protocolVersion,
    required this.method,
    required this.name,
  }) : errorResponse = null;

  const StatelessHttpHeaderValidation.rejected(this.errorResponse)
    : protocolVersion = null,
      method = null,
      name = null;

  final String? protocolVersion;
  final String? method;
  final String? name;
  final StatelessHttpResponse? errorResponse;

  bool get isValid => errorResponse == null;
}

/// Validation failure surfaced with JSON-RPC `-32602` (`Invalid params`).
final class StatelessMcpValidationException implements Exception {
  const StatelessMcpValidationException({
    required this.errorCode,
    required this.message,
    this.path,
    this.jsonRpcCode = StatelessMcpProtocol.errorInvalidParams,
  });

  final int jsonRpcCode;
  final String errorCode;
  final String message;
  final String? path;

  Map<String, Object?> toJsonRpcError() => {
    'code': jsonRpcCode,
    'message': message,
    'data': {
      'code': errorCode,
      if (path != null && path!.isNotEmpty) 'path': path,
    },
  };

  @override
  String toString() =>
      'StatelessMcpValidationException($jsonRpcCode, $errorCode, path=$path): $message';
}
