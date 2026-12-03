/// Failures at the MCP transport boundary. Tool-reported failures remain results.
sealed class McpTransportException implements Exception {
  const McpTransportException(this.message);
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

final class McpTransportTimeout extends McpTransportException {
  const McpTransportTimeout() : super('MCP request timed out.');
}

final class McpTransportClosed extends McpTransportException {
  const McpTransportClosed() : super('MCP connection is closed.');
}

final class McpTransportProtocolError extends McpTransportException {
  const McpTransportProtocolError(this.code, super.message);
  final int code;
}

final class McpTransportMalformedResult extends McpTransportException {
  const McpTransportMalformedResult(super.message);
}

final class McpTransportUnavailable extends McpTransportException {
  const McpTransportUnavailable() : super('MCP endpoint is unavailable.');
}

final class McpTransportCancelled extends McpTransportException {
  const McpTransportCancelled() : super('MCP request was cancelled.');
}
