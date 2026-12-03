import 'package:agentools/agentools.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'mcp_dart_mapping.dart';

/// `McpTransport` backed by `McpClient` with modern-only negotiation.
final class McpDartTransport implements McpTransport {
  /// [requestTimeout] bounds each tools/call and task read; when omitted the
  /// mcp_dart default (60 seconds) applies. A timed-out call fails with an
  /// [McpError] whose code is [ErrorCode.requestTimeout] and its HTTP request
  /// is cancelled.
  McpDartTransport({McpClient? client, Duration? requestTimeout})
    : _client = client ?? _createClient(),
      _requestOptions = requestTimeout == null
          ? null
          : RequestOptions(timeout: requestTimeout) {
    if (requestTimeout != null && requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
        requestTimeout,
        'requestTimeout',
        'must be positive',
      );
    }
  }

  McpClient _client;
  final RequestOptions? _requestOptions;

  static McpClient _createClient() {
    return McpClient(
      const Implementation(name: 'agentools-mcp-dart', version: '0.0.1'),
      options: const McpClientOptions(protocol: McpProtocol.require2026),
    );
  }

  @override
  Future<void> connect(Uri endpoint) async {
    try {
      await _client.connect(
        _DefaultCompleteTransport(StreamableHttpClientTransport(endpoint)),
      );
    } on McpError catch (error) {
      final supported = error.data is Map
          ? (error.data as Map)['supported']
          : null;
      if (error.code != ErrorCode.unsupportedProtocolVersion.value ||
          supported is! Iterable ||
          !supported.contains('2026-07-28')) {
        rethrow;
      }
      // A stateless server may deliberately reject the first request and ask the
      // client to retry a supported version, including the same preferred one.
      _client = _createClient();
      await _client.connect(
        _DefaultCompleteTransport(StreamableHttpClientTransport(endpoint)),
      );
    }
  }

  @override
  Future<void> close() => _client.close();

  @override
  Future<McpDiscoverSnapshot> discoverTools() async {
    await _client.discoverServer();
    // The server lists every version it supports; the snapshot reports the
    // one this client negotiated, not whichever the server listed first.
    final protocolVersion = _client.getProtocolVersion();
    if (protocolVersion == null) {
      throw StateError(
        'server/discover finished without a negotiated version.',
      );
    }
    final tools = <McpToolDescriptor>[];
    final cursors = <String>{};
    String? cursor;
    do {
      final page = await _client.listTools(
        params: cursor == null ? null : ListToolsRequest(cursor: cursor),
        options: _requestOptions,
      );
      tools.addAll(page.tools.map(mapToolDescriptor));
      cursor = page.nextCursor;
      if (cursor != null && !cursors.add(cursor)) {
        throw const FormatException('tools/list returned a repeated cursor.');
      }
      if (cursors.length >= 256) {
        throw const FormatException('tools/list exceeds the 256-page limit.');
      }
    } while (cursor != null);
    return McpDiscoverSnapshot(
      protocolVersion: protocolVersion,
      tools: List.unmodifiable(tools),
    );
  }

  @override
  Future<McpToolCallResult> invokeTool(McpToolInvocation invocation) {
    return _sendToolCall(
      CallToolRequest(
        name: invocation.toolName,
        arguments: invocation.arguments,
        inputResponses: mapInputResponses(invocation.inputResponses),
        requestState: invocation.requestState,
      ),
    );
  }

  @override
  Future<McpToolCallResult> resumeClarification(McpClarificationRetry retry) {
    return _sendToolCall(
      CallToolRequest(
        name: retry.invocation.toolName,
        arguments: retry.invocation.arguments,
        inputResponses: mapInputResponses(retry.inputResponses),
        requestState: retry.requestState,
      ),
    );
  }

  @override
  Future<McpTaskSnapshot> fetchTaskState(String taskId) async {
    final task = await _client.request<Task>(
      JsonRpcGetTaskRequest(id: -1, getParams: GetTaskRequest(taskId: taskId)),
      Task.fromJson,
      _requestOptions,
    );
    return mapTask(task);
  }

  Future<McpToolCallResult> _sendToolCall(CallToolRequest params) async {
    try {
      PayloadLimit.arguments.assertFits(
        Canonicalizer().canonicalize(params.arguments),
      );
    } on ToolExecutionException catch (failure) {
      return payloadFailure(failure);
    }
    final result = await _client.request<BaseResultData>(
      JsonRpcCallToolRequest(id: -1, params: params.toJson()),
      _parseToolCallResult,
      _requestOptions,
    );
    return mapToolCallResult(result);
  }

  BaseResultData _parseToolCallResult(Map<String, dynamic> json) {
    final resultType = json['resultType'];
    switch (resultType) {
      case resultTypeInputRequired:
        return InputRequiredResult.fromJson(json);
      case resultTypeTask:
        return CreateTaskExtensionResult.fromJson(json);
      case resultTypeComplete:
        return CallToolResult.fromJson(json);
      default:
        // mcp_dart validates resultType first; this guards against a future
        // result kind being read as a completed call.
        throw FormatException('Unsupported tools/call resultType: $resultType');
    }
  }
}

/// Applies the stateless tools/call default before mcp_dart validates the
/// response envelope. Discovery remains strict: only tool responses may omit
/// resultType and mean `complete`.
final class _DefaultCompleteTransport
    implements
        Transport,
        ProtocolVersionAwareTransport,
        ToolParameterHeaderAwareTransport,
        RequestCancellationAwareTransport {
  _DefaultCompleteTransport(this._inner) {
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
