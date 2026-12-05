import 'package:agentools/agentools.dart';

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
}

/// Structured HTTP + JSON-RPC response produced by the stateless MCP profile.
final class StatelessHttpResponse {
  StatelessHttpResponse({
    required this.statusCode,
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) : headers = Map.unmodifiable(headers),
       body = Map.unmodifiable(body) {
    for (final key in headers.keys) {
      if (key.toLowerCase() ==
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

/// Validates `MCP-Protocol-Version`, `Mcp-Method`, and `Mcp-Name` strictly
/// before JSON-RPC dispatching, blocking header spoofing (`-32020`) and
/// unsupported protocol versions (`-32022`).
abstract final class StatelessHttpHeaderGuard {
  static const _dashNameMethods = <String>{
    'server/discover',
    'tools/list',
    'initialize',
    'notifications/initialized',
  };

  static StatelessHttpHeaderValidation validate(
    Map<String, String> headers,
    Map<String, Object?> jsonRpcBody,
  ) {
    final normalized = <String, String>{
      for (final entry in headers.entries) entry.key.toLowerCase(): entry.value,
    };
    final requestId = jsonRpcBody['id'];

    final sessionHeader =
        normalized[StatelessMcpProtocol.headerSessionId.toLowerCase()];
    if (sessionHeader != null && sessionHeader.isNotEmpty) {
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

    final headerName =
        normalized[StatelessMcpProtocol.headerName.toLowerCase()];
    final rawParams = jsonRpcBody['params'];
    final params = rawParams is Map
        ? Map<String, Object?>.from(rawParams)
        : const <String, Object?>{};

    final String? expectedName;
    if (bodyMethod == 'tools/call') {
      final toolName = params['name'];
      expectedName = toolName is String && toolName.isNotEmpty
          ? toolName
          : null;
    } else if (bodyMethod == 'resources/read') {
      final uri = params['uri'];
      expectedName = uri is String && uri.isNotEmpty ? uri : null;
    } else if (_dashNameMethods.contains(bodyMethod)) {
      expectedName = '-';
    } else {
      expectedName = headerName != null && headerName.isNotEmpty
          ? headerName
          : null;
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
        'error': {
          'code': code,
          'message': message,
          'data': ?data,
        },
      },
    );
  }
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

/// Recursive token-boundary validator for boundary-free tool schemas, runtime
/// `tools/call` arguments, `annotations <-> _meta` consistency, and
/// `x-provenance` tags.
abstract final class ForbiddenContextArgumentGuard {
  static final RegExp forbiddenNamePattern = RegExp(
    r'(^|_)(org|tenant|actor|subject|persona|rls|trusted|impersonat[a-z]*)(_|$)'
    r'|(^|_)(company_id|account_id|tenant_account_id|role_id|active_role|on_behalf|placement_epoch|policy_epoch)(_|$)'
    r'|^(orgId|tenantId|actorId|activeRoleId|subjectId|rlsContext|companyId|accountId|onBehalfOf|placementEpoch|policyEpoch)$',
  );

  static const allowedProvenance = <String>{
    'server_resolved',
    'optimistic_assertion',
    'enum_closed',
    'llm_free',
  };

  static bool isForbiddenName(String name) =>
      forbiddenNamePattern.hasMatch(name);

  /// Recursively checks `params.arguments` for forbidden context keys at any
  /// nesting depth.
  static void validateArguments(Object? arguments, {String path = 'arguments'}) {
    if (arguments is Map) {
      for (final entry in arguments.entries) {
        final key = entry.key.toString();
        final childPath = path.isEmpty ? key : '$path.$key';
        if (isForbiddenName(key)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message: 'Forbidden context boundary argument: $key',
            path: childPath,
          );
        }
        validateArguments(entry.value, path: childPath);
      }
      return;
    }
    if (arguments is List) {
      for (var index = 0; index < arguments.length; index++) {
        validateArguments(arguments[index], path: '$path[$index]');
      }
    }
  }

  /// Recursively validates `inputSchema` (`required`, root/nested `properties`,
  /// array `items`, combinators, and `x-provenance` tags).
  static void validateInputSchema(
    Map<String, Object?> inputSchema, {
    String path = 'inputSchema',
  }) {
    final requiredList = inputSchema['required'];
    if (requiredList is List) {
      for (final item in requiredList) {
        if (item is String && isForbiddenName(item)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message: 'Forbidden context boundary argument in required: $item',
            path: '$path.required.$item',
          );
        }
      }
    }

    final provenance = inputSchema['x-provenance'];
    if (provenance != null &&
        (provenance is! String || !allowedProvenance.contains(provenance))) {
      throw StatelessMcpValidationException(
        errorCode: 'invalid_provenance',
        message: 'Unsupported x-provenance value: $provenance',
        path: '$path.x-provenance',
      );
    }

    final properties = inputSchema['properties'];
    if (properties is Map) {
      for (final entry in properties.entries) {
        final name = entry.key.toString();
        final propPath = '$path.properties.$name';
        if (isForbiddenName(name)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message: 'Forbidden context boundary property in schema: $name',
            path: propPath,
          );
        }
        if (entry.value is Map) {
          validateInputSchema(
            Map<String, Object?>.from(entry.value as Map),
            path: propPath,
          );
        }
      }
    }

    final items = inputSchema['items'];
    if (items is Map) {
      validateInputSchema(
        Map<String, Object?>.from(items),
        path: '$path.items',
      );
    }

    for (final keyword in const ['allOf', 'anyOf', 'oneOf']) {
      final list = inputSchema[keyword];
      if (list is List) {
        for (var i = 0; i < list.length; i++) {
          final branch = list[i];
          if (branch is Map) {
            validateInputSchema(
              Map<String, Object?>.from(branch),
              path: '$path.$keyword[$i]',
            );
          }
        }
      }
    }

    for (final defsKey in const [r'$defs', 'definitions']) {
      final defs = inputSchema[defsKey];
      if (defs is Map) {
        for (final entry in defs.entries) {
          if (entry.value is Map) {
            validateInputSchema(
              Map<String, Object?>.from(entry.value as Map),
              path: '$path.$defsKey.${entry.key}',
            );
          }
        }
      }
    }
  }

  /// Validates a tool descriptor's `inputSchema`, `x-provenance` tags, and
  /// `annotations <-> _meta` `allOf` consistency rules.
  static void validateDescriptor(Map<String, Object?> descriptor) {
    final inputSchema = descriptor['inputSchema'];
    if (inputSchema is! Map) {
      throw const StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Descriptor inputSchema must be an object.',
        path: 'inputSchema',
      );
    }
    validateInputSchema(Map<String, Object?>.from(inputSchema));

    final annotationsRaw = descriptor['annotations'];
    final metaRaw = descriptor['_meta'];
    if (annotationsRaw is! Map || metaRaw is! Map) {
      throw const StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Descriptor must include annotations and _meta objects.',
      );
    }
    final annotations = Map<String, Object?>.from(annotationsRaw);
    final meta = Map<String, Object?>.from(metaRaw);
    final actionRaw = meta['dev.agentools/action'];
    if (actionRaw is! Map) {
      throw const StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Descriptor _meta must include dev.agentools/action.',
        path: '_meta.dev.agentools/action',
      );
    }
    final action = Map<String, Object?>.from(actionRaw);

    final sideEffect = action['sideEffect'] ?? action['side_effect'];
    if (sideEffect is! String ||
        !const {'read', 'draft', 'write', 'irreversible'}
            .contains(sideEffect)) {
      throw StatelessMcpValidationException(
        errorCode: 'invalid_descriptor',
        message: 'Unsupported action sideEffect: $sideEffect',
        path: '_meta.dev.agentools/action.sideEffect',
      );
    }

    final readOnlyHint = annotations['readOnlyHint'];
    final destructiveHint = annotations['destructiveHint'];
    final idempotentHint = annotations['idempotentHint'];
    if (readOnlyHint is! bool ||
        destructiveHint is! bool ||
        idempotentHint is! bool) {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message:
            'annotations must define boolean readOnlyHint, destructiveHint, and idempotentHint.',
        path: 'annotations',
      );
    }

    // allOf rule 1: read <=> (readOnlyHint == true && destructiveHint == false)
    if (sideEffect == 'read') {
      if (!readOnlyHint || destructiveHint) {
        throw const StatelessMcpValidationException(
          errorCode: 'annotations_meta_mismatch',
          message:
              'read sideEffect requires readOnlyHint == true and destructiveHint == false.',
          path: 'annotations',
        );
      }
    } else if (readOnlyHint) {
      throw StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message:
            'Non-read sideEffect ($sideEffect) requires readOnlyHint == false.',
        path: 'annotations.readOnlyHint',
      );
    }

    // allOf rule 2: irreversible => destructiveHint == true
    if (sideEffect == 'irreversible' && !destructiveHint) {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'irreversible sideEffect requires destructiveHint == true.',
        path: 'annotations.destructiveHint',
      );
    }

    // allOf rule 3: idempotentCommit == true => idempotentHint == true
    final idempotentCommit =
        action['idempotentCommit'] ?? action['idempotent_commit'];
    if (idempotentCommit == true && !idempotentHint) {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'idempotentCommit == true requires idempotentHint == true.',
        path: 'annotations.idempotentHint',
      );
    }

    // write/irreversible confirmation rule when confirmation field is present
    final confirmation = action['confirmation'];
    if ((sideEffect == 'write' || sideEffect == 'irreversible') &&
        confirmation != null &&
        confirmation != 'confirm') {
      throw const StatelessMcpValidationException(
        errorCode: 'annotations_meta_mismatch',
        message: 'write/irreversible actions require confirmation == confirm.',
        path: '_meta.dev.agentools/action.confirmation',
      );
    }

    // irreversible actions must never be tier3Eligible
    final securityRaw = meta['com.axioma/security'];
    if (sideEffect == 'irreversible' && securityRaw is Map) {
      if (securityRaw['tier3Eligible'] == true) {
        throw const StatelessMcpValidationException(
          errorCode: 'annotations_meta_mismatch',
          message: 'irreversible sideEffect requires tier3Eligible == false.',
          path: '_meta.com.axioma/security.tier3Eligible',
        );
      }
    }
  }
}

typedef StatelessMcpDispatcher =
    Future<Map<String, Object?>> Function(
      String method,
      Map<String, Object?> params,
      String protocolVersion,
    );

/// Server-side Stateless Streamable HTTP MCP `2026-07-28` profile with
/// `405` rejection on `GET`/`DELETE`, header anti-spoofing (`-32020`),
/// protocol version enforcement (`-32022`), canonical `server/discover` with
/// deterministic `catalogMerkleRoot`, 12-month zero-session shim for
/// `2025-11-25` clients, and [ForbiddenContextArgumentGuard] enforcement.
final class StatelessMcpServerProfile {
  StatelessMcpServerProfile({
    this.serverName = 'agentools-mcp',
    this.serverVersion = '1.0.0',
    required List<Map<String, Object?>> toolDescriptors,
    this.ttlMs = 300000,
    this.cacheScope = 'private',
    DateTime? legacy2025ShimExpiresAt,
    DateTime Function()? clock,
    Canonicalizer? canonicalizer,
  }) : _canonicalizer = canonicalizer ?? Canonicalizer(),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       legacy2025ShimExpiresAt =
           legacy2025ShimExpiresAt ?? DateTime.utc(2027, 7, 28) {
    final copy = <Map<String, Object?>>[];
    for (final descriptor in toolDescriptors) {
      ForbiddenContextArgumentGuard.validateDescriptor(descriptor);
      copy.add(Map<String, Object?>.unmodifiable(descriptor));
    }
    copy.sort((a, b) {
      final left = (a['name'] ?? '').toString();
      final right = (b['name'] ?? '').toString();
      return _compareUtf16(left, right);
    });
    _toolDescriptors = List<Map<String, Object?>>.unmodifiable(copy);
    catalogMerkleRoot = computeCatalogMerkleRoot(
      _toolDescriptors,
      canonicalizer: _canonicalizer,
    );
  }

  final String serverName;
  final String serverVersion;
  final int ttlMs;
  final String cacheScope;
  final DateTime legacy2025ShimExpiresAt;
  final Canonicalizer _canonicalizer;
  final DateTime Function() _clock;
  late final List<Map<String, Object?>> _toolDescriptors;

  /// Deterministic `sha256:<hex64>` Merkle root over UTF-16BE sorted canonical
  /// tool descriptors.
  late final String catalogMerkleRoot;

  int _legacy2025ShimCalls = 0;

  /// Deprecation counter incremented when a `2025-11-25` client uses the
  /// stateless `initialize` / `notifications/initialized` compatibility shim.
  int get legacy2025ShimCalls => _legacy2025ShimCalls;

  /// Always zero: stateless profile never allocates server-side sessions.
  int get activeSessionCount => 0;

  List<Map<String, Object?>> get toolDescriptors => _toolDescriptors;

  static String computeCatalogMerkleRoot(
    List<Map<String, Object?>> descriptors, {
    Canonicalizer? canonicalizer,
  }) {
    final jcs = canonicalizer ?? Canonicalizer();
    if (descriptors.isEmpty) {
      return 'sha256:${_sha256Hex('[]')}';
    }
    final leaves =
        descriptors
            .map((descriptor) => _sha256Hex(jcs.canonicalize(descriptor)))
            .toList()
          ..sort(_compareUtf16);

    var level = leaves;
    while (level.length > 1) {
      final next = <String>[];
      for (var i = 0; i < level.length; i += 2) {
        final left = level[i];
        final right = i + 1 < level.length ? level[i + 1] : left;
        next.add(_sha256Hex('$left:$right'));
      }
      level = next;
    }
    return 'sha256:${level.single}';
  }

  Future<StatelessHttpResponse> handleHttpRequest({
    required String httpMethod,
    required Map<String, String> headers,
    Map<String, Object?>? jsonRpcBody,
    StatelessMcpDispatcher? dispatcher,
  }) async {
    final upperMethod = httpMethod.toUpperCase();
    if (upperMethod == 'GET' ||
        upperMethod == 'DELETE' ||
        upperMethod != 'POST') {
      return StatelessHttpResponse(
        statusCode: 405,
        headers: const {
          'allow': 'POST',
          'content-type': 'application/json',
        },
        body: const {
          'jsonrpc': '2.0',
          'id': null,
          'error': {
            'code': StatelessMcpProtocol.errorInvalidRequest,
            'message': 'Method Not Allowed',
          },
        },
      );
    }

    if (jsonRpcBody == null) {
      return StatelessHttpResponse(
        statusCode: 400,
        headers: const {'content-type': 'application/json'},
        body: const {
          'jsonrpc': '2.0',
          'id': null,
          'error': {
            'code': StatelessMcpProtocol.errorInvalidRequest,
            'message': 'Missing JSON-RPC body.',
          },
        },
      );
    }

    final validation = StatelessHttpHeaderGuard.validate(headers, jsonRpcBody);
    if (!validation.isValid) {
      return validation.errorResponse!;
    }

    final id = jsonRpcBody['id'];
    final method = validation.method!;
    final protocolVersion = validation.protocolVersion!;
    final rawParams = jsonRpcBody['params'];
    final params = rawParams is Map
        ? Map<String, Object?>.from(rawParams)
        : const <String, Object?>{};

    if (method == 'server/discover') {
      return _ok(id, {
        'protocolVersion': StatelessMcpProtocol.version2026,
        'supportedVersions': StatelessMcpProtocol.supportedVersions,
        'serverInfo': {'name': serverName, 'version': serverVersion},
        'agentools': const {'specRev': 'v1', 'declaredLevel': 'L3'},
        'capabilities': const {
          'tools': {'listChanged': false},
          'resources': {'subscribe': false},
        },
        'catalogMerkleRoot': catalogMerkleRoot,
        'ttlMs': ttlMs,
        'cacheScope': cacheScope,
      });
    }

    if (method == 'initialize' || method == 'notifications/initialized') {
      if (protocolVersion != StatelessMcpProtocol.version2025 ||
          !legacy2025ShimExpiresAt.isAfter(_clock())) {
        return StatelessHttpResponse(
          statusCode: 400,
          headers: const {'content-type': 'application/json'},
          body: {
            'jsonrpc': '2.0',
            'id': id,
            'error': {
              'code': StatelessMcpProtocol.errorUnsupportedProtocolVersion,
              'message': 'UnsupportedProtocolVersion',
              'data': const {
                'reason':
                    'Stateful initialize is unsupported; use server/discover on 2026-07-28.',
              },
            },
          },
        );
      }
      _legacy2025ShimCalls++;
      if (method == 'notifications/initialized') {
        return _ok(id, const {'acknowledged': true, 'statelessShim': true});
      }
      return _ok(id, {
        'protocolVersion': StatelessMcpProtocol.version2025,
        'serverInfo': {'name': serverName, 'version': serverVersion},
        'capabilities': const {
          'tools': {'listChanged': false},
          'resources': {'subscribe': false},
        },
        'statelessShim': true,
      });
    }

    if (method == 'tools/list') {
      return _ok(id, {'tools': _toolDescriptors});
    }

    if (method == 'tools/call') {
      final arguments = params['arguments'];
      try {
        ForbiddenContextArgumentGuard.validateArguments(arguments);
        PayloadLimit.arguments.assertFits(
          _canonicalizer.canonicalize(arguments ?? const <String, Object?>{}),
        );
      } on StatelessMcpValidationException catch (error) {
        return StatelessHttpResponse(
          statusCode: 400,
          headers: const {'content-type': 'application/json'},
          body: {
            'jsonrpc': '2.0',
            'id': id,
            'error': error.toJsonRpcError(),
          },
        );
      } on ToolExecutionException catch (failure) {
        return StatelessHttpResponse(
          statusCode: 400,
          headers: const {'content-type': 'application/json'},
          body: {
            'jsonrpc': '2.0',
            'id': id,
            'error': {
              'code': StatelessMcpProtocol.errorInvalidParams,
              'message': failure.error.title,
              'data': failure.error.toMap(),
            },
          },
        );
      }
    }

    if (dispatcher == null) {
      return StatelessHttpResponse(
        statusCode: 404,
        headers: const {'content-type': 'application/json'},
        body: {
          'jsonrpc': '2.0',
          'id': id,
          'error': {
            'code': StatelessMcpProtocol.errorMethodNotFound,
            'message': 'Method not found: $method',
          },
        },
      );
    }

    final result = await dispatcher(method, params, protocolVersion);
    return _ok(id, result);
  }

  static StatelessHttpResponse _ok(Object? id, Map<String, Object?> result) {
    return StatelessHttpResponse(
      statusCode: 200,
      headers: const {'content-type': 'application/json'},
      body: {'jsonrpc': '2.0', 'id': id, 'result': result},
    );
  }

  static String _sha256Hex(String input) {
    final fp = ArgumentsFingerprint.fromJcs(input).value;
    return fp.substring('sha-256:'.length);
  }

  static int _compareUtf16(String left, String right) {
    final leftUnits = left.codeUnits;
    final rightUnits = right.codeUnits;
    final limit = leftUnits.length < rightUnits.length
        ? leftUnits.length
        : rightUnits.length;
    for (var i = 0; i < limit; i++) {
      final diff = leftUnits[i] - rightUnits[i];
      if (diff != 0) return diff;
    }
    return leftUnits.length - rightUnits.length;
  }
}
