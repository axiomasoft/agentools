import 'dart:convert';

import 'protocol.dart';

/// Validates `Origin`/`Host`/`Content-Type`, `MCP-Protocol-Version`,
/// `Mcp-Method`, and `Mcp-Name` strictly before JSON-RPC dispatching, blocking
/// header spoofing (`-32020`), DNS rebinding (`403`), and unsupported protocol
/// versions (`-32022`).
abstract final class StatelessHttpHeaderGuard {
  static const maxHeaderValueBytes = 4096;

  static const _dashNameMethods = <String>{
    'server/discover',
    'tools/list',
    'prompts/list',
    'resources/list',
    'resources/templates/list',
    'initialize',
    'notifications/initialized',
  };

  static const _taskIdMethods = <String>{
    'tasks/get',
    'tasks/update',
    'tasks/cancel',
  };

  /// Validates HTTP-level DNS rebinding and content-type defenses on `POST`.
  /// Absent `Origin` stays permitted for non-browser callers.
  static StatelessHttpResponse? validateTransportHeaders(
    Map<String, String> headers, {
    Set<String> allowedOrigins = const {},
    Set<String> allowedHosts = const {},
  }) {
    final normalized = <String, String>{};
    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      if (normalized.containsKey(lower)) {
        return _errorResponse(
          statusCode: 400,
          id: null,
          code: StatelessMcpProtocol.errorHeaderMismatch,
          message: 'HeaderMismatch',
          data: {'reason': 'Duplicate header differing only by case: $lower'},
        );
      }
      if (_containsCtl(entry.key) || _containsCtl(entry.value)) {
        return _errorResponse(
          statusCode: 400,
          id: null,
          code: StatelessMcpProtocol.errorHeaderMismatch,
          message: 'HeaderMismatch',
          data: const {'reason': 'Control character in request header.'},
        );
      }
      normalized[lower] = entry.value;
    }

    final host = normalized['host']?.trim().toLowerCase();
    if (allowedHosts.isNotEmpty) {
      final lowerAllowedHosts = allowedHosts
          .map((h) => h.trim().toLowerCase())
          .toSet();
      if (host == null || !lowerAllowedHosts.contains(host)) {
        return _errorResponse(
          statusCode: 403,
          id: null,
          code: StatelessMcpProtocol.errorInvalidRequest,
          message: 'HostForbidden',
          data: const {'reason': 'Host header is not allowlisted.'},
        );
      }
    }

    final origin = normalized['origin']?.trim();
    if (origin != null && origin.isNotEmpty) {
      final lowerOrigin = origin.toLowerCase();
      if (allowedOrigins.isNotEmpty) {
        final lowerAllowedOrigins = allowedOrigins
            .map((o) => o.trim().toLowerCase())
            .toSet();
        if (!lowerAllowedOrigins.contains(lowerOrigin)) {
          return _errorResponse(
            statusCode: 403,
            id: null,
            code: StatelessMcpProtocol.errorInvalidRequest,
            message: 'OriginForbidden',
            data: const {'reason': 'Origin header is not allowlisted.'},
          );
        }
      } else if (host != null && host.isNotEmpty) {
        final parsed = Uri.tryParse(origin);
        final originAuthority = parsed == null || !parsed.hasAuthority
            ? null
            : (parsed.hasPort ? '${parsed.host}:${parsed.port}' : parsed.host)
                  .toLowerCase();
        if (originAuthority == null || originAuthority != host) {
          return _errorResponse(
            statusCode: 403,
            id: null,
            code: StatelessMcpProtocol.errorInvalidRequest,
            message: 'OriginForbidden',
            data: const {'reason': 'Origin does not match Host.'},
          );
        }
      }
    }

    final contentType = normalized['content-type']?.trim();
    if (contentType != null && contentType.isNotEmpty) {
      final mediaType = contentType.split(';').first.trim().toLowerCase();
      if (mediaType != 'application/json') {
        return _errorResponse(
          statusCode: 415,
          id: null,
          code: StatelessMcpProtocol.errorInvalidRequest,
          message: 'UnsupportedMediaType',
          data: const {'expected': 'application/json'},
        );
      }
    }

    return null;
  }

  static StatelessHttpHeaderValidation validate(
    Map<String, String> headers,
    Map<String, Object?> jsonRpcBody, {
    bool requireDashNameHeader = true,
    bool allowUnknownMethods = false,
  }) {
    final normalized = <String, String>{};
    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      if (normalized.containsKey(lower)) {
        return StatelessHttpHeaderValidation.rejected(
          _errorResponse(
            statusCode: 400,
            id: null,
            code: StatelessMcpProtocol.errorHeaderMismatch,
            message: 'HeaderMismatch',
            data: {'reason': 'Duplicate header differing only by case: $lower'},
          ),
        );
      }
      if (_containsCtl(entry.key) || _containsCtl(entry.value)) {
        return StatelessHttpHeaderValidation.rejected(
          _errorResponse(
            statusCode: 400,
            id: null,
            code: StatelessMcpProtocol.errorHeaderMismatch,
            message: 'HeaderMismatch',
            data: const {'reason': 'Control character in request header.'},
          ),
        );
      }
      normalized[lower] = entry.value;
    }

    final requestId = jsonRpcBody['id'];
    if (jsonRpcBody['jsonrpc'] != '2.0' || !_isValidJsonRpcId(requestId)) {
      return StatelessHttpHeaderValidation.rejected(
        _errorResponse(
          statusCode: 400,
          id: _isValidJsonRpcId(requestId) ? requestId : null,
          code: StatelessMcpProtocol.errorInvalidRequest,
          message: 'Invalid Request',
          data: const {
            'reason': 'Expected jsonrpc "2.0" and scalar id (string, number, or null).',
          },
        ),
      );
    }

    if (normalized.containsKey(
      StatelessMcpProtocol.headerSessionId.toLowerCase(),
    )) {
      return StatelessHttpHeaderValidation.rejected(
        _errorResponse(
          statusCode: 400,
          id: requestId,
          code: StatelessMcpProtocol.errorHeaderMismatch,
          message: 'HeaderMismatch',
          data: const {
            'reason': 'Mcp-Session-Id is forbidden on stateless endpoints.',
          },
        ),
      );
    }

    final version =
        normalized[StatelessMcpProtocol.headerProtocolVersion.toLowerCase()];
    if (version == null ||
        !StatelessMcpProtocol.supportedVersions.contains(version)) {
      return StatelessHttpHeaderValidation.rejected(
        _errorResponse(
          statusCode: 400,
          id: requestId,
          code: StatelessMcpProtocol.errorUnsupportedProtocolVersion,
          message: 'UnsupportedProtocolVersion',
          data: {
            'received': version,
            'supported': StatelessMcpProtocol.supportedVersions,
          },
        ),
      );
    }

    final bodyMethod = jsonRpcBody['method'];
    final headerMethod =
        normalized[StatelessMcpProtocol.headerMethod.toLowerCase()];
    if (bodyMethod is! String ||
        bodyMethod.isEmpty ||
        headerMethod == null ||
        headerMethod != bodyMethod) {
      return StatelessHttpHeaderValidation.rejected(
        _errorResponse(
          statusCode: 400,
          id: requestId,
          code: StatelessMcpProtocol.errorHeaderMismatch,
          message: 'HeaderMismatch',
          data: const {'header': StatelessMcpProtocol.headerMethod},
        ),
      );
    }

    final rawHeaderName =
        normalized[StatelessMcpProtocol.headerName.toLowerCase()];
    final headerName = rawHeaderName == null
        ? null
        : _decodeMcpHeaderValue(rawHeaderName);
    if (rawHeaderName != null && headerName == null) {
      return StatelessHttpHeaderValidation.rejected(
        _errorResponse(
          statusCode: 400,
          id: requestId,
          code: StatelessMcpProtocol.errorHeaderMismatch,
          message: 'HeaderMismatch',
          data: const {'header': StatelessMcpProtocol.headerName},
        ),
      );
    }

    final rawParams = jsonRpcBody['params'];
    final params = rawParams is Map
        ? Map<String, Object?>.from(rawParams)
        : const <String, Object?>{};

    if (_dashNameMethods.contains(bodyMethod)) {
      final validDashName =
          headerName == '-' || (!requireDashNameHeader && headerName == null);
      if (!validDashName) {
        return StatelessHttpHeaderValidation.rejected(
          _errorResponse(
            statusCode: 400,
            id: requestId,
            code: StatelessMcpProtocol.errorHeaderMismatch,
            message: 'HeaderMismatch',
            data: const {'header': StatelessMcpProtocol.headerName},
          ),
        );
      }
      return StatelessHttpHeaderValidation.ok(
        protocolVersion: version,
        method: bodyMethod,
        name: headerName ?? '-',
      );
    }

    final String? expectedName;
    if (bodyMethod == 'tools/call' || bodyMethod == 'prompts/get') {
      final toolName = params['name'];
      expectedName = toolName is String && toolName.isNotEmpty
          ? toolName
          : null;
    } else if (bodyMethod == 'resources/read') {
      final uri = params['uri'];
      expectedName = uri is String && uri.isNotEmpty ? uri : null;
    } else if (_taskIdMethods.contains(bodyMethod)) {
      final taskId = params['taskId'];
      expectedName = taskId is String && taskId.isNotEmpty ? taskId : null;
    } else if (allowUnknownMethods) {
      expectedName = headerName != null && headerName.isNotEmpty
          ? headerName
          : null;
    } else {
      expectedName = null;
    }

    if (headerName == null ||
        expectedName == null ||
        headerName != expectedName) {
      return StatelessHttpHeaderValidation.rejected(
        _errorResponse(
          statusCode: 400,
          id: requestId,
          code: StatelessMcpProtocol.errorHeaderMismatch,
          message: 'HeaderMismatch',
          data: const {'header': StatelessMcpProtocol.headerName},
        ),
      );
    }

    return StatelessHttpHeaderValidation.ok(
      protocolVersion: version,
      method: bodyMethod,
      name: headerName,
    );
  }

  static String? _decodeMcpHeaderValue(String value) {
    if (value.length > maxHeaderValueBytes || _containsCtl(value)) {
      return null;
    }
    if (value.startsWith('=?base64?') && value.endsWith('?=')) {
      const prefixLen = 9; // '=?base64?'.length
      const suffixLen = 2; // '?='.length
      if (value.length < prefixLen + suffixLen) {
        return null;
      }
      final encoded = value.substring(prefixLen, value.length - suffixLen);
      if (encoded.isEmpty) {
        return null;
      }
      try {
        final decodedBytes = base64Decode(encoded);
        if (decodedBytes.length > maxHeaderValueBytes) {
          return null;
        }
        final decoded = utf8.decode(decodedBytes);
        if (_containsCtl(decoded)) {
          return null;
        }
        return decoded;
      } on FormatException {
        return null;
      }
    }
    return value;
  }

  static bool _isValidJsonRpcId(Object? id) =>
      id == null || id is String || (id is num && id.isFinite);

  static bool _containsCtl(String value) =>
      value.contains('\r') || value.contains('\n') || value.contains('\x00');

  static StatelessHttpResponse _errorResponse({
    required int statusCode,
    required Object? id,
    required int code,
    required String message,
    Map<String, Object?>? data,
  }) {
    return StatelessHttpResponse(
      statusCode: statusCode,
      headers: const {'content-type': 'application/json'},
      body: {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message, 'data': ?data},
      },
    );
  }
}
