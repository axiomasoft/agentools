import 'dart:convert';

import 'package:agentools/agentools.dart';

import 'mrtr_state_sealer.dart';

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

  static StatelessHttpHeaderValidation validate(
    Map<String, String> headers,
    Map<String, Object?> jsonRpcBody, {
    bool requireDashNameHeader = true,
  }) {
    final normalized = <String, String>{
      for (final entry in headers.entries) entry.key.toLowerCase(): entry.value,
    };
    final requestId = jsonRpcBody['id'];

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
      final validDashName = headerName == '-' ||
          (!requireDashNameHeader && headerName == null);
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

  static String? _decodeMcpHeaderValue(String value) {
    if (value.startsWith('=?base64?') && value.endsWith('?=')) {
      final encoded = value.substring('=?base64?'.length, value.length - 2);
      try {
        return utf8.decode(base64Decode(encoded));
      } on FormatException {
        return null;
      }
    }
    return value;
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

  /// Recursively validates `inputSchema` (`required`, `dependentRequired`,
  /// root/nested `properties`, `dependentSchemas`, `dependencies`,
  /// `patternProperties`, `additionalProperties`, `unevaluatedProperties`,
  /// `propertyNames`, array `items`/`prefixItems`/`additionalItems`/
  /// `unevaluatedItems`/`contains`, combinators `allOf`/`anyOf`/`oneOf`/`not`,
  /// conditionals `if`/`then`/`else`, `$defs`/`definitions`, and
  /// `x-provenance` tags).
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

    if (inputSchema.containsKey('x-provenance')) {
      final provenance = inputSchema['x-provenance'];
      if (provenance is! String || !allowedProvenance.contains(provenance)) {
        throw StatelessMcpValidationException(
          errorCode: 'invalid_provenance',
          message: 'Unsupported x-provenance value: $provenance',
          path: '$path.x-provenance',
        );
      }
    }

    final dependentRequired = inputSchema['dependentRequired'];
    if (dependentRequired is Map) {
      for (final entry in dependentRequired.entries) {
        final key = entry.key.toString();
        final entryPath = '$path.dependentRequired.$key';
        if (isForbiddenName(key)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message:
                'Forbidden context boundary property in dependentRequired: $key',
            path: entryPath,
          );
        }
        final deps = entry.value;
        if (deps is List) {
          for (final dep in deps) {
            if (dep is String && isForbiddenName(dep)) {
              throw StatelessMcpValidationException(
                errorCode: 'boundary_arg_forbidden',
                message:
                    'Forbidden context boundary property in dependentRequired: $dep',
                path: '$entryPath.$dep',
              );
            }
          }
        }
      }
    }

    for (final namedMapKey in const ['properties', 'dependentSchemas']) {
      final map = inputSchema[namedMapKey];
      if (map is Map) {
        for (final entry in map.entries) {
          final name = entry.key.toString();
          final propPath = '$path.$namedMapKey.$name';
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
    }

    final dependencies = inputSchema['dependencies'];
    if (dependencies is Map) {
      for (final entry in dependencies.entries) {
        final name = entry.key.toString();
        final depPath = '$path.dependencies.$name';
        if (isForbiddenName(name)) {
          throw StatelessMcpValidationException(
            errorCode: 'boundary_arg_forbidden',
            message:
                'Forbidden context boundary property in dependencies: $name',
            path: depPath,
          );
        }
        final value = entry.value;
        if (value is Map) {
          validateInputSchema(Map<String, Object?>.from(value), path: depPath);
        } else if (value is List) {
          for (final item in value) {
            if (item is String && isForbiddenName(item)) {
              throw StatelessMcpValidationException(
                errorCode: 'boundary_arg_forbidden',
                message:
                    'Forbidden context boundary property in dependencies: $item',
                path: '$depPath.$item',
              );
            }
          }
        }
      }
    }

    final propertyNames = inputSchema['propertyNames'];
    if (propertyNames is Map) {
      final pnMap = Map<String, Object?>.from(propertyNames);
      final constName = pnMap['const'];
      if (constName is String && isForbiddenName(constName)) {
        throw StatelessMcpValidationException(
          errorCode: 'boundary_arg_forbidden',
          message:
              'Forbidden context boundary property in propertyNames.const: $constName',
          path: '$path.propertyNames.const',
        );
      }
      final enumNames = pnMap['enum'];
      if (enumNames is List) {
        for (final item in enumNames) {
          if (item is String && isForbiddenName(item)) {
            throw StatelessMcpValidationException(
              errorCode: 'boundary_arg_forbidden',
              message:
                  'Forbidden context boundary property in propertyNames.enum: $item',
              path: '$path.propertyNames.enum.$item',
            );
          }
        }
      }
      validateInputSchema(pnMap, path: '$path.propertyNames');
    }

    for (final subschemaKey in const [
      'additionalProperties',
      'unevaluatedProperties',
      'additionalItems',
      'unevaluatedItems',
      'contains',
      'not',
      'if',
      'then',
      'else',
    ]) {
      final sub = inputSchema[subschemaKey];
      if (sub is Map) {
        validateInputSchema(
          Map<String, Object?>.from(sub),
          path: '$path.$subschemaKey',
        );
      }
    }

    final items = inputSchema['items'];
    if (items is Map) {
      validateInputSchema(
        Map<String, Object?>.from(items),
        path: '$path.items',
      );
    } else if (items is List) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (item is Map) {
          validateInputSchema(
            Map<String, Object?>.from(item),
            path: '$path.items[$i]',
          );
        }
      }
    }

    for (final listKeyword in const ['prefixItems', 'allOf', 'anyOf', 'oneOf']) {
      final list = inputSchema[listKeyword];
      if (list is List) {
        for (var i = 0; i < list.length; i++) {
          final branch = list[i];
          if (branch is Map) {
            validateInputSchema(
              Map<String, Object?>.from(branch),
              path: '$path.$listKeyword[$i]',
            );
          }
        }
      }
    }

    for (final mapKey in const ['patternProperties', r'$defs', 'definitions']) {
      final defs = inputSchema[mapKey];
      if (defs is Map) {
        for (final entry in defs.entries) {
          if (entry.value is Map) {
            validateInputSchema(
              Map<String, Object?>.from(entry.value as Map),
              path: '$path.$mapKey.${entry.key}',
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

/// Authenticated caller context supplied by the host edge for stateless MRTR
/// `requestState` sealing and verification inside [StatelessMcpServerProfile].
final class MrtrCallerContext {
  const MrtrCallerContext({
    required this.tenantId,
    required this.principalId,
    required this.policyEpoch,
    required this.engagementEpoch,
    required this.persona,
    this.expectedArgumentsFingerprint,
  });

  final String tenantId;
  final String principalId;
  final int policyEpoch;
  final int engagementEpoch;
  final String persona;
  final String? expectedArgumentsFingerprint;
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
/// `2025-11-25` clients, [ForbiddenContextArgumentGuard] enforcement, and
/// mandatory [MrtrStateSealer] sealing/unsealing for MRTR `input_required`
/// round-trips.
final class StatelessMcpServerProfile {
  StatelessMcpServerProfile({
    this.serverName = 'agentools-mcp',
    this.serverVersion = '1.0.0',
    required List<Map<String, Object?>> toolDescriptors,
    this.ttlMs = 300000,
    this.cacheScope = 'private',
    this.requireDashNameHeader = true,
    this._mrtrSealer,
    this.mrtrStateTtl = const Duration(minutes: 10),
    DateTime? legacy2025ShimExpiresAt,
    DateTime Function()? clock,
    Canonicalizer? canonicalizer,
  }) : _canonicalizer = canonicalizer ?? Canonicalizer(),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       legacy2025ShimExpiresAt =
           legacy2025ShimExpiresAt ?? DateTime.utc(2027, 7, 28) {
    if (mrtrStateTtl <= Duration.zero) {
      throw ArgumentError.value(
        mrtrStateTtl,
        'mrtrStateTtl',
        'must be positive',
      );
    }
    final copy = <Map<String, Object?>>[];
    final digestsByTool = <String, String>{};
    final schemaPinsByTool = <String, String>{};
    for (final descriptor in toolDescriptors) {
      final frozen = _deepFreezeMap(descriptor);
      ForbiddenContextArgumentGuard.validateDescriptor(frozen);
      copy.add(frozen);
      final toolName = frozen['name'];
      if (toolName is String && toolName.isNotEmpty) {
        final canonical = _canonicalizer.canonicalize(frozen);
        final hex = _sha256Hex(canonical);
        digestsByTool[toolName] = 'sha-256:$hex';
        final meta = frozen['_meta'];
        final explicitPin = meta is Map ? meta['com.axioma/schemaPin'] : null;
        schemaPinsByTool[toolName] =
            explicitPin is String && explicitPin.isNotEmpty
            ? explicitPin
            : 'sha256:$hex';
      }
    }
    copy.sort((a, b) {
      final left = (a['name'] ?? '').toString();
      final right = (b['name'] ?? '').toString();
      return _compareUtf16(left, right);
    });
    _toolDescriptors = List<Map<String, Object?>>.unmodifiable(copy);
    _descriptorDigestsByTool = Map<String, String>.unmodifiable(digestsByTool);
    _schemaPinsByTool = Map<String, String>.unmodifiable(schemaPinsByTool);
    catalogMerkleRoot = computeCatalogMerkleRoot(
      _toolDescriptors,
      canonicalizer: _canonicalizer,
    );
  }

  final String serverName;
  final String serverVersion;
  final int ttlMs;
  final String cacheScope;
  final bool requireDashNameHeader;
  final Duration mrtrStateTtl;
  final DateTime legacy2025ShimExpiresAt;
  final Canonicalizer _canonicalizer;
  final DateTime Function() _clock;
  final MrtrStateSealer? _mrtrSealer;
  late final List<Map<String, Object?>> _toolDescriptors;
  late final Map<String, String> _descriptorDigestsByTool;
  late final Map<String, String> _schemaPinsByTool;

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

  /// Returns the canonical `sha-256:<hex64>` descriptor digest for [toolName],
  /// or `null` when [toolName] is not registered in this profile.
  String? descriptorDigestFor(String toolName) =>
      _descriptorDigestsByTool[toolName];

  /// Returns the pinned `schemaPin` for [toolName], or `null` when [toolName]
  /// is not registered in this profile.
  String? schemaPinFor(String toolName) => _schemaPinsByTool[toolName];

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
    MrtrCallerContext? mrtrContext,
    void Function(MrtrPendingState state)? onMrtrStateVerified,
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

    final validation = StatelessHttpHeaderGuard.validate(
      headers,
      jsonRpcBody,
      requireDashNameHeader: requireDashNameHeader,
    );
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
        'resultType': 'complete',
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
      return _ok(id, {
        'resultType': 'complete',
        'tools': _toolDescriptors,
        'ttlMs': ttlMs,
        'cacheScope': cacheScope,
      });
    }

    String? calledToolName;
    if (method == 'tools/call') {
      calledToolName = validation.name;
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

      if (params.containsKey('requestState') &&
          params['requestState'] != null) {
        final rawRequestState = params['requestState'];
        if (rawRequestState is! String || rawRequestState.isEmpty) {
          return _invalidParamsError(
            id,
            errorCode: 'mrtr_state_malformed',
            message: 'requestState must be a non-empty sealed string.',
          );
        }
        final sealer = _mrtrSealer;
        if (sealer == null || mrtrContext == null) {
          return _invalidParamsError(
            id,
            errorCode: 'mrtr_sealer_required',
            message:
                'Stateless MRTR requestState verification requires a configured MrtrStateSealer and MrtrCallerContext.',
          );
        }
        final toolName = calledToolName!;
        final descriptorDigest = _descriptorDigestsByTool[toolName];
        final schemaPin = _schemaPinsByTool[toolName];
        if (descriptorDigest == null || schemaPin == null) {
          return _invalidParamsError(
            id,
            errorCode: 'mrtr_unknown_tool',
            message: 'Tool is not registered for MRTR state verification: $toolName',
          );
        }
        final actualArgumentsFingerprint = ArgumentsFingerprint.fromArguments(
          arguments ?? const <String, Object?>{},
          _canonicalizer,
        ).value;
        if (mrtrContext.expectedArgumentsFingerprint != null &&
            mrtrContext.expectedArgumentsFingerprint !=
                actualArgumentsFingerprint) {
          return _invalidParamsError(
            id,
            errorCode: 'mrtr_state_contextMismatch',
            message:
                'Stateless MRTR requestState argumentsFingerprint does not match caller context.',
          );
        }
        try {
          final verified = sealer.unseal(
            rawRequestState,
            context: MrtrStateContext(
              tenantId: mrtrContext.tenantId,
              principalId: mrtrContext.principalId,
              toolName: toolName,
              descriptorDigest: descriptorDigest,
              expectedPolicyEpoch: mrtrContext.policyEpoch,
              expectedEngagementEpoch: mrtrContext.engagementEpoch,
              expectedPersona: mrtrContext.persona,
              expectedSchemaPin: schemaPin,
              expectedArgumentsFingerprint: actualArgumentsFingerprint,
            ),
            now: _clock(),
          );
          onMrtrStateVerified?.call(verified);
        } on MrtrStateSealException catch (failure) {
          return _invalidParamsError(
            id,
            errorCode: 'mrtr_state_${failure.kind.name}',
            message: failure.message,
          );
        }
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

    final result = Map<String, Object?>.from(
      await dispatcher(method, params, protocolVersion),
    );
    if (method == 'tools/call') {
      final resultType = result['resultType'];
      if (resultType == null) {
        result['resultType'] = 'complete';
      } else if (resultType == 'input_required') {
        final sealer = _mrtrSealer;
        final toolName = calledToolName!;
        final descriptorDigest = _descriptorDigestsByTool[toolName];
        final schemaPin = _schemaPinsByTool[toolName];
        if (sealer == null ||
            mrtrContext == null ||
            descriptorDigest == null ||
            schemaPin == null) {
          return StatelessHttpResponse(
            statusCode: 500,
            headers: const {'content-type': 'application/json'},
            body: {
              'jsonrpc': '2.0',
              'id': id,
              'error': const {
                'code': StatelessMcpProtocol.errorInternalError,
                'message':
                    'input_required responses require a configured MrtrStateSealer, MrtrCallerContext, and registered tool descriptor.',
                'data': {'code': 'mrtr_sealer_required'},
              },
            },
          );
        }

        final now = _clock();
        final rawState = result['requestState'];
        final Map<String, Object?> payload;
        if (rawState == null) {
          payload = const <String, Object?>{};
        } else if (rawState is Map) {
          payload = Map<String, Object?>.from(rawState);
        } else if (rawState is String) {
          payload = {'state': rawState};
        } else {
          return StatelessHttpResponse(
            statusCode: 500,
            headers: const {'content-type': 'application/json'},
            body: {
              'jsonrpc': '2.0',
              'id': id,
              'error': const {
                'code': StatelessMcpProtocol.errorInternalError,
                'message':
                    'Dispatcher returned an unsupported requestState payload type.',
                'data': {'code': 'mrtr_state_malformed'},
              },
            },
          );
        }

        final pendingState = MrtrPendingState(
          tenantId: mrtrContext.tenantId,
          principalId: mrtrContext.principalId,
          toolName: toolName,
          descriptorDigest: descriptorDigest,
          policyEpoch: mrtrContext.policyEpoch,
          engagementEpoch: mrtrContext.engagementEpoch,
          persona: mrtrContext.persona,
          schemaPin: schemaPin,
          argumentsFingerprint: ArgumentsFingerprint.fromArguments(
            params['arguments'] ?? const <String, Object?>{},
            _canonicalizer,
          ).value,
          issuedAt: now,
          expiresAt: now.add(mrtrStateTtl),
          payload: payload,
        );
        result['requestState'] = sealer.seal(pendingState);
      }
    }
    return _ok(id, result);
  }

  static StatelessHttpResponse _invalidParamsError(
    Object? id, {
    required String errorCode,
    required String message,
  }) {
    return StatelessHttpResponse(
      statusCode: 400,
      headers: const {'content-type': 'application/json'},
      body: {
        'jsonrpc': '2.0',
        'id': id,
        'error': {
          'code': StatelessMcpProtocol.errorInvalidParams,
          'message': message,
          'data': {'code': errorCode},
        },
      },
    );
  }

  static Map<String, Object?> _deepFreezeMap(Map<Object?, Object?> map) =>
      Map<String, Object?>.unmodifiable({
        for (final entry in map.entries)
          entry.key.toString(): _deepFreezeValue(entry.value),
      });

  static Object? _deepFreezeValue(Object? value) {
    if (value is Map) {
      return _deepFreezeMap(value);
    }
    if (value is List) {
      return List<Object?>.unmodifiable(value.map(_deepFreezeValue));
    }
    return value;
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
