import 'package:agentools/agentools.dart';

import '../internal/collections.dart';
import '../mrtr_state_sealer.dart';
import 'argument_guard.dart';
import 'header_guard.dart';
import 'protocol.dart';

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

typedef StatelessMcpDispatcher = Future<Map<String, Object?>> Function(
  String method,
  Map<String, Object?> params,
  String protocolVersion,
);

/// Server-side Stateless Streamable HTTP MCP `2026-07-28` profile with
/// `405` rejection on `GET`/`DELETE`, Origin/Host/Content-Type checks,
/// header anti-spoofing (`-32020`), protocol version enforcement (`-32022`),
/// canonical `server/discover` with deterministic `catalogMerkleRoot`,
/// 12-month zero-session shim for `2025-11-25` clients,
/// [ForbiddenContextArgumentGuard] enforcement, and mandatory
/// [MrtrStateSealer] sealing/unsealing for MRTR `input_required` round-trips.
final class StatelessMcpServerProfile {
  StatelessMcpServerProfile({
    this.serverName = 'agentools-mcp',
    this.serverVersion = '1.0.0',
    required List<Map<String, Object?>> toolDescriptors,
    this.ttlMs = 300000,
    this.cacheScope = 'private',
    this.requireDashNameHeader = true,
    this.allowedOrigins = const {},
    this.allowedHosts = const {},
    this.allowUnknownMethods = false,
    DescriptorPolicyHook? descriptorPolicyHook =
        ForbiddenContextArgumentGuard.defaultDescriptorPolicyHook,
    MrtrStateSealer? mrtrSealer,
    this.mrtrStateTtl = const Duration(minutes: 10),
    DateTime? legacy2025ShimExpiresAt,
    DateTime Function()? clock,
    Canonicalizer? canonicalizer,
  }) : // ignore: prefer_initializing_formals
       _mrtrSealer = mrtrSealer,
       _canonicalizer = canonicalizer ?? Canonicalizer(),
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
    final seenNames = <String>{};
    for (final descriptor in toolDescriptors) {
      final frozen = deepFreezeMap(descriptor);
      ForbiddenContextArgumentGuard.validateDescriptor(
        frozen,
        policyHook: descriptorPolicyHook,
      );
      final toolName = frozen['name'];
      if (toolName is String && toolName.isNotEmpty) {
        if (!seenNames.add(toolName)) {
          throw ArgumentError.value(
            toolName,
            'toolDescriptors',
            'Duplicate tool descriptor name: $toolName',
          );
        }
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
      copy.add(frozen);
    }
    copy.sort((a, b) {
      final left = (a['name'] ?? '').toString();
      final right = (b['name'] ?? '').toString();
      return compareUtf16(left, right);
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
  final Set<String> allowedOrigins;
  final Set<String> allowedHosts;
  final bool allowUnknownMethods;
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
          ..sort(compareUtf16);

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
        headers: const {'allow': 'POST', 'content-type': 'application/json'},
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

    final transportError = StatelessHttpHeaderGuard.validateTransportHeaders(
      headers,
      allowedOrigins: allowedOrigins,
      allowedHosts: allowedHosts,
    );
    if (transportError != null) {
      return transportError;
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
      allowUnknownMethods: allowUnknownMethods,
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
                'reason': 'Stateful initialize is unsupported; use server/discover on 2026-07-28.',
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
      if (!_descriptorDigestsByTool.containsKey(calledToolName)) {
        return StatelessHttpResponse(
          statusCode: 404,
          headers: const {'content-type': 'application/json'},
          body: {
            'jsonrpc': '2.0',
            'id': id,
            'error': {
              'code': StatelessMcpProtocol.errorMethodNotFound,
              'message': 'Unknown tool: $calledToolName',
            },
          },
        );
      }
      final arguments = params['arguments'];
      try {
        ForbiddenContextArgumentGuard.validateCallParams(params);
        PayloadLimit.arguments.assertFits(
          _canonicalizer.canonicalize(arguments ?? const <String, Object?>{}),
        );
      } on StatelessMcpValidationException catch (error) {
        return StatelessHttpResponse(
          statusCode: 400,
          headers: const {'content-type': 'application/json'},
          body: {'jsonrpc': '2.0', 'id': id, 'error': error.toJsonRpcError()},
        );
      } on CanonicalizationException catch (error) {
        return _invalidParamsError(
          id,
          errorCode: 'invalid_arguments_json',
          message: error.message,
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
            message: 'Stateless MRTR requestState verification requires a configured MrtrStateSealer and MrtrCallerContext.',
          );
        }
        final toolName = calledToolName!;
        final descriptorDigest = _descriptorDigestsByTool[toolName]!;
        final schemaPin = _schemaPinsByTool[toolName]!;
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
            message: 'Stateless MRTR requestState argumentsFingerprint does not match caller context.',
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
                'message': 'input_required responses require a configured MrtrStateSealer, MrtrCallerContext, and registered tool descriptor.',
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
                'message': 'Dispatcher returned an unsupported requestState payload type.',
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
}
