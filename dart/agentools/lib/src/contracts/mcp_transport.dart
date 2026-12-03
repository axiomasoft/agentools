import 'mcp_cancellation_token.dart';
import 'mcp_transport_exception.dart';
import 'mcp_transport_types.dart';

/// Network transport for MCP modern-era calls. Implementations live outside
/// core; this port carries only agentools-owned types.
abstract interface class McpTransport {
  /// Negotiation may throw [McpTransportTimeout], [McpTransportUnavailable],
  /// [McpTransportMalformedResult], [McpTransportProtocolError] or [McpTransportClosed].
  Future<void> connect(Uri endpoint);

  /// Closes the connection. Network failures surface as [McpTransportUnavailable].
  Future<void> close();

  /// Runs `server/discover` and returns the negotiated protocol plus all tools.
  /// Implementations must reject repeated cursors and bound page traversal.
  /// Failures use the same exception types as [connect].
  Future<McpDiscoverSnapshot> discoverTools();

  /// Invokes `tools/call`, surfacing `input_required` instead of auto-filling.
  /// May throw [McpTransportCancelled] or a failure listed on [connect].
  Future<McpToolCallResult> invokeTool(
    McpToolInvocation invocation, {
    McpCancellationToken? cancellation,
  });

  /// Delivers MRTR answers on the same logical tool call (CLR-6).
  /// May throw [McpTransportCancelled] or a failure listed on [connect].
  Future<McpToolCallResult> resumeClarification(
    McpClarificationRetry retry, {
    McpCancellationToken? cancellation,
  });

  /// Reads the current task status from the counterparty (document 07).
  /// May throw [McpTransportCancelled] or a failure listed on [connect].
  Future<McpTaskSnapshot> fetchTaskState(
    String taskId, {
    McpCancellationToken? cancellation,
  });
}
