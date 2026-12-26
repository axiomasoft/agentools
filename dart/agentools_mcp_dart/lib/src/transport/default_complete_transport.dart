import 'package:agentools/agentools.dart';
import 'package:mcp_dart/mcp_dart.dart';

final class CancellationSignal implements AbortSignal {
  CancellationSignal(this.token);
  final McpCancellationToken token;

  @override
  bool get aborted => token.isCancelled;
  @override
  McpTransportCancelled get reason => const McpTransportCancelled();
  @override
  Stream<void> get onAbort => token.onCancel;
  @override
  void throwIfAborted() {
    if (aborted) throw reason;
  }
}

/// Applies the stateless tools/call default before mcp_dart validates the
/// response envelope. Discovery remains strict: only tool responses may omit
/// resultType and mean `complete`.
final class DefaultCompleteTransport
    implements
        Transport,
        ProtocolVersionAwareTransport,
        ToolParameterHeaderAwareTransport,
        RequestCancellationAwareTransport {
  DefaultCompleteTransport(this._inner) {
    _inner.onclose = () {
      _toolCallIds.clear();
      onclose?.call();
    };
    _inner.onerror = (error) => onerror?.call(error);
    _inner.onmessage = _receive;
  }

  final StreamableHttpClientTransport _inner;

  /// tools/call requests still waiting for a response. Entries leave on
  /// response, error, cancellation or close, so abandoned calls do not pile
  /// up for the lifetime of a long-lived client.
  final Set<RequestId> _toolCallIds = {};

  @override
  void Function()? onclose;

  @override
  void Function(Error error)? onerror;

  @override
  void Function(JsonRpcMessage message)? onmessage;

  @override
  String? get sessionId => _inner.sessionId;

  @override
  String? get protocolVersion => _inner.protocolVersion;

  @override
  set protocolVersion(String? value) => _inner.protocolVersion = value;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> close() {
    _toolCallIds.clear();
    return _inner.close();
  }

  @override
  Future<void> send(JsonRpcMessage message, {int? relatedRequestId}) async {
    final toolCallId =
        message is JsonRpcRequest && message.method == Method.toolsCall
        ? message.id
        : null;
    if (toolCallId != null) {
      _toolCallIds.add(toolCallId);
    }
    try {
      await _inner.send(message, relatedRequestId: relatedRequestId);
    } catch (_) {
      _toolCallIds.remove(toolCallId);
      rethrow;
    }
  }

  void _receive(JsonRpcMessage message) {
    if (message is JsonRpcResponse && _toolCallIds.remove(message.id)) {
      final result = message.result;
      if (!result.containsKey('resultType')) {
        onmessage?.call(
          JsonRpcResponse(
            id: message.id,
            result: {...result, 'resultType': resultTypeComplete},
            meta: message.meta,
          ),
        );
        return;
      }
    } else if (message is JsonRpcError) {
      _toolCallIds.remove(message.id);
    }
    onmessage?.call(message);
  }

  @override
  void setToolParameterHeaderMappings(ToolParameterHeaderMappings mappings) =>
      _inner.setToolParameterHeaderMappings(mappings);

  @override
  bool canCancelRequest(RequestId requestId) =>
      _inner.canCancelRequest(requestId);

  @override
  Future<void> cancelRequest(RequestId requestId) {
    _toolCallIds.remove(requestId);
    return _inner.cancelRequest(requestId);
  }
}
