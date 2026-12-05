import 'dart:io';

import 'package:agentools/agentools.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'mcp_dart_mapping.dart';
import 'stateless_http_guard.dart';

/// `McpTransport` backed by `McpClient` with modern-only stateless `2026-07-28`
/// negotiation (`mcp_dart: ^2.4.4`).
final class McpDartTransport implements McpTransport {
  /// Bounds individual tool and task requests. The driver default is 60 seconds.
  ///
  /// When [enforceBoundaryFreeArguments] is `true`, [invokeTool] and
  /// [resumeClarification] also run [ForbiddenContextArgumentGuard.validateArguments]
  /// before sending `tools/call`.
  McpDartTransport({
    McpClient? client,
    Duration? requestTimeout,
    this.enforceBoundaryFreeArguments = false,
  }) : _client = client ?? _createClient(),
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
  final bool enforceBoundaryFreeArguments;

  static McpClient _createClient() {
    return McpClient(
      const Implementation(name: 'agentools-mcp-dart', version: '0.0.1'),
      options: const McpClientOptions(protocol: McpProtocol.require2026),
    );
  }

  static _DefaultCompleteTransport _createHttpTransport(Uri endpoint) {
    return _DefaultCompleteTransport(
      StreamableHttpClientTransport(
        endpoint,
        opts: const StreamableHttpClientTransportOptions(
          requestInit: {
            'headers': {StatelessMcpProtocol.headerName: '-'},
          },
        ),
      ),
    );
  }

  @override
  Future<void> connect(Uri endpoint) => _guard(() async {
    try {
      await _client.connect(_createHttpTransport(endpoint));
    } on McpError catch (error) {
      final supported = error.data is Map
          ? (error.data as Map)['supported']
          : null;
      if (error.code != ErrorCode.unsupportedProtocolVersion.value ||
          supported is! Iterable ||
          !supported.contains(StatelessMcpProtocol.version2026)) {
        rethrow;
      }
      // A stateless server may deliberately reject the first request and ask the
      // client to retry a supported version, including the same preferred one.
      _client = _createClient();
      await _client.connect(_createHttpTransport(endpoint));
    }
  });

  @override
  Future<void> close() => _guard(_client.close);

  @override
  Future<McpDiscoverSnapshot> discoverTools() => _guard(() async {
    await _client.discoverServer();
    // The server lists every version it supports; the snapshot reports the
    // one this client negotiated, not whichever the server listed first.
    final protocolVersion = _client.getProtocolVersion();
    if (protocolVersion == null) {
      throw const FormatException(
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
  });

  @override
  Future<McpToolCallResult> invokeTool(
    McpToolInvocation invocation, {
    McpCancellationToken? cancellation,
  }) => _guard(
    () => _sendToolCall(
      CallToolRequest(
        name: invocation.toolName,
        arguments: invocation.arguments,
        inputResponses: mapInputResponses(invocation.inputResponses),
        requestState: invocation.requestState,
      ),
      cancellation,
    ),
  );

  @override
  Future<McpToolCallResult> resumeClarification(
    McpClarificationRetry retry, {
    McpCancellationToken? cancellation,
  }) => _guard(
    () => _sendToolCall(
      CallToolRequest(
        name: retry.invocation.toolName,
        arguments: retry.invocation.arguments,
        inputResponses: mapInputResponses(retry.inputResponses),
        requestState: retry.requestState,
      ),
      cancellation,
    ),
  );

  @override
  Future<McpTaskSnapshot> fetchTaskState(
    String taskId, {
    McpCancellationToken? cancellation,
  }) => _guard(() async {
    final task = await _client.request<Task>(
      JsonRpcGetTaskRequest(id: -1, getParams: GetTaskRequest(taskId: taskId)),
      Task.fromJson,
      _options(cancellation),
    );
    return mapTask(task);
  });

  Future<McpToolCallResult> _sendToolCall(
    CallToolRequest params,
    McpCancellationToken? cancellation,
  ) async {
    if (enforceBoundaryFreeArguments) {
      try {
        ForbiddenContextArgumentGuard.validateArguments(params.arguments);
      } on StatelessMcpValidationException catch (failure) {
        throw McpTransportProtocolError(failure.jsonRpcCode, failure.message);
      }
    }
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
      _options(cancellation),
    );
    return mapToolCallResult(result);
  }

  RequestOptions? _options(McpCancellationToken? token) => token == null
      ? _requestOptions
      : RequestOptions(
          timeout: _requestOptions?.timeout,
          signal: _CancellationSignal(token),
        );

  Future<T> _guard<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on McpError catch (error) {
      if (error.code == ErrorCode.requestTimeout.value) {
        throw const McpTransportTimeout();
      }
      if (error.code == ErrorCode.connectionClosed.value) {
        throw const McpTransportClosed();
      }
      // mcp_dart wraps local result decoder failures as JSON-RPC internal errors.
      if (error.code == ErrorCode.internalError.value &&
          error.message.startsWith('Failed to parse result for ')) {
        final detail = error.data;
        final reason = detail is String
            ? detail.split('\n').first
            : error.message;
        throw McpTransportMalformedResult(reason);
      }
      throw McpTransportProtocolError(error.code, error.message);
    } on FormatException catch (error) {
      throw McpTransportMalformedResult(error.message);
    } on StateError catch (error) {
      if (_client.transport == null ||
          error.message == 'Connection is closing.') {
        throw const McpTransportClosed();
      }
      rethrow;
    } on IOException {
      throw const McpTransportUnavailable();
    } on StreamableHttpError {
      throw const McpTransportUnavailable();
    }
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

final class _CancellationSignal implements AbortSignal {
  _CancellationSignal(this.token);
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
