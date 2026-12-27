import 'dart:convert';
import 'dart:typed_data';

import 'package:agentools_mcp_dart/agentools_mcp_dart.dart';
import 'package:test/test.dart';

Uint8List _hexToBytes(String hex) {
  final clean = hex.replaceAll(RegExp(r'\s+'), '');
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _bytesToHex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Map<String, Object?> _readTool(String name) => {
  'name': name,
  'description': 'Purpose: Read item.\nCall when: Needed.\nRequired arguments: id.\nExample: {"id":"1"}',
  'inputSchema': {
    'type': 'object',
    'properties': {
      'id': {'type': 'string'},
    },
  },
  'annotations': {
    'readOnlyHint': true,
    'destructiveHint': false,
    'idempotentHint': true,
    'openWorldHint': false,
  },
  '_meta': {
    'dev.agentools/action': {
      'sideEffect': 'read',
      'confirmation': 'none',
      'idempotentCommit': true,
    },
  },
};

void main() {
  group('Constant-time Poly1305 and ChaCha20Poly1305StateSealer hardening', () {
    test('matches RFC 8439 Section 2.5.2 Poly1305 test vector', () {
      final key = _hexToBytes(
        '85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b',
      );
      final msg = Uint8List.fromList(
        utf8.encode('Cryptographic Forum Research Group'),
      );
      final tag = ChaCha20Poly1305StateSealer.poly1305Mac(key, msg);
      expect(_bytesToHex(tag), 'a8061dc1305136c6c22b8baf0c0127a9');
    });

    test('dispose zeroizes key and rejects further seal/open calls', () {
      final sealer = ChaCha20Poly1305StateSealer(
        Uint8List.fromList(List<int>.filled(32, 0x33)),
      );
      sealer.dispose();
      expect(sealer.isDisposed, isTrue);
      expect(
        () => sealer.seal(plaintext: Uint8List(4), aad: Uint8List(0)),
        throwsStateError,
      );
      expect(
        () => sealer.open(sealed: Uint8List(32), aad: Uint8List(0)),
        throwsStateError,
      );
    });
  });

  group('MrtrStateSealer hardening', () {
    final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
    MrtrPendingState state({
      String tenantId = 't1',
      String principalId = 'p1',
      Map<String, Object?> payload = const {'step': 'confirm'},
    }) => MrtrPendingState(
      tenantId: tenantId,
      principalId: principalId,
      toolName: 'tool_a',
      descriptorDigest: 'sha-256:${'a' * 64}',
      policyEpoch: 1,
      engagementEpoch: 1,
      persona: 'user',
      schemaPin: 'sha256:${'b' * 64}',
      argumentsFingerprint: 'sha-256:${'c' * 64}',
      issuedAt: now,
      expiresAt: now.add(const Duration(minutes: 5)),
      payload: payload,
    );

    MrtrStateContext ctx({String tenantId = 't1', String principalId = 'p1'}) =>
        MrtrStateContext(
          tenantId: tenantId,
          principalId: principalId,
          toolName: 'tool_a',
          descriptorDigest: 'sha-256:${'a' * 64}',
          expectedPolicyEpoch: 1,
          expectedEngagementEpoch: 1,
          expectedPersona: 'user',
          expectedSchemaPin: 'sha256:${'b' * 64}',
          expectedArgumentsFingerprint: 'sha-256:${'c' * 64}',
        );

    test('uses injective length-prefixed AAD', () {
      final aad1 = MrtrStateSealer.buildAad(
        tenantId: 'a:b',
        principalId: 'c',
        toolName: 'tool',
        descriptorDigest: 'd',
      );
      final aad2 = MrtrStateSealer.buildAad(
        tenantId: 'a',
        principalId: 'b:c',
        toolName: 'tool',
        descriptorDigest: 'd',
      );
      expect(aad1, isNot(equals(aad2)));
    });

    test(
      'enforces version v == 1, maxSealedBytes, and canonical base64url',
      () {
        final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
        final sealer = MrtrStateSealer.withKey(key, maxSealedBytes: 1024);

        expect(
          () => MrtrPendingState.fromJson({...state().toJson(), 'v': 2}),
          throwsA(isA<MrtrStateSealException>()),
        );

        final sealed = sealer.seal(state());
        expect(
          () => sealer.unseal('$sealed=', context: ctx(), now: now),
          throwsA(isA<MrtrStateSealException>()),
        );

        expect(
          () => sealer.seal(state(payload: {'big': 'x' * 1024})),
          throwsA(isA<MrtrStateSealException>()),
        );
      },
    );

    test('supports mrtr2 keyring rotation and rejects unknown key id', () {
      final oldSealer = ChaCha20Poly1305StateSealer(
        Uint8List.fromList(List<int>.filled(32, 1)),
      );
      final newSealer = ChaCha20Poly1305StateSealer(
        Uint8List.fromList(List<int>.filled(32, 2)),
      );
      final issuer = MrtrStateSealer(
        sealer: oldSealer,
        activeKeyId: 'k1',
        keyring: {'k1': oldSealer},
      );
      final token = issuer.seal(state());
      expect(token, startsWith('mrtr2.k1.'));

      final rotated = MrtrStateSealer(
        sealer: newSealer,
        activeKeyId: 'k2',
        keyring: {'k1': oldSealer, 'k2': newSealer},
      );
      expect(
        rotated
            .unseal(
              token,
              context: ctx(),
              now: now.add(const Duration(seconds: 1)),
            )
            .tenantId,
        't1',
      );

      final dropped = MrtrStateSealer(
        sealer: newSealer,
        activeKeyId: 'k2',
        keyring: {'k2': newSealer},
      );
      expect(
        () => dropped.unseal(
          token,
          context: ctx(),
          now: now.add(const Duration(seconds: 1)),
        ),
        throwsA(
          isA<MrtrStateSealException>().having(
            (e) => e.kind,
            'kind',
            MrtrStateFailureKind.authenticationFailed,
          ),
        ),
      );
    });
  });

  group('StatelessHttpHeaderGuard and server profile hardening', () {
    test(
      'enforces Origin/Host DNS-rebinding and Content-Type checks',
      () async {
        final profile = StatelessMcpServerProfile(
          toolDescriptors: [_readTool('safe_read')],
        );

        // Absent Origin still allowed for non-browser callers.
        final noOrigin = await profile.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'Host': 'localhost:8080',
            'Content-Type': 'application/json; charset=utf-8',
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'server/discover',
          },
        );
        expect(noOrigin.statusCode, 200);

        // Mismatched Origin vs Host -> 403.
        final badOrigin = await profile.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'Host': 'localhost:8080',
            'Origin': 'https://evil.example',
            'Content-Type': 'application/json',
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'server/discover',
          },
        );
        expect(badOrigin.statusCode, 403);

        // Wrong Content-Type -> 415.
        final badCt = await profile.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'Content-Type': 'text/plain',
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'server/discover',
          },
        );
        expect(badCt.statusCode, 415);
      },
    );

    test('rejects short base64 header without RangeError, duplicate headers, unknown methods, bad jsonrpc/id, and CRLF responses', () {
      // No RangeError on '=?base64?='
      final shortB64 = StatelessHttpHeaderGuard.validate(
        const {
          'MCP-Protocol-Version': '2026-07-28',
          'Mcp-Method': 'tools/call',
          'Mcp-Name': '=?base64?=',
        },
        const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {'name': 'safe_read'},
        },
      );
      expect(shortB64.isValid, isFalse);

      // Duplicate case-insensitive headers rejected.
      final dupHeaders = StatelessHttpHeaderGuard.validate(
        const {
          'MCP-Protocol-Version': '2026-07-28',
          'mcp-protocol-version': '2025-11-25',
          'Mcp-Method': 'server/discover',
          'Mcp-Name': '-',
        },
        const {'jsonrpc': '2.0', 'id': 1, 'method': 'server/discover'},
      );
      expect(dupHeaders.isValid, isFalse);

      // Unknown method fails closed on Mcp-Name spoofing.
      final unknown = StatelessHttpHeaderGuard.validate(
        const {
          'MCP-Protocol-Version': '2026-07-28',
          'Mcp-Method': 'evil/custom',
          'Mcp-Name': 'spoofed',
        },
        const {'jsonrpc': '2.0', 'id': 1, 'method': 'evil/custom'},
      );
      expect(unknown.isValid, isFalse);

      // Invalid jsonrpc version / non-scalar id rejected.
      final badId = StatelessHttpHeaderGuard.validate(
        const {
          'MCP-Protocol-Version': '2026-07-28',
          'Mcp-Method': 'server/discover',
          'Mcp-Name': '-',
        },
        const {'jsonrpc': '1.0', 'id': [], 'method': 'server/discover'},
      );
      expect(badId.isValid, isFalse);

      // CRLF in response headers rejected.
      expect(
        () => StatelessHttpResponse(
          statusCode: 200,
          headers: const {'x-evil': 'ok\r\nSet-Cookie: a=b'},
          body: const {},
        ),
        throwsArgumentError,
      );
    });

    test('rejects duplicate tools, unknown tools, forbidden token-split names, excessive depth, and extra params', () async {
      expect(
        () => StatelessMcpServerProfile(
          toolDescriptors: [_readTool('dup_tool'), _readTool('dup_tool')],
        ),
        throwsArgumentError,
      );

      for (final name in [
        'tenant-id',
        'TENANT_ID',
        'xPrincipal',
        'engagement_epoch',
        'caller',
        'sessionId',
      ]) {
        expect(
          ForbiddenContextArgumentGuard.isForbiddenName(name),
          isTrue,
          reason: '$name must be forbidden',
        );
      }

      Object? deep = {'ok': true};
      for (var i = 0; i < 70; i++) {
        deep = {'nested': deep};
      }
      expect(
        () => ForbiddenContextArgumentGuard.validateArguments(deep),
        throwsA(isA<StatelessMcpValidationException>()),
      );

      final profile = StatelessMcpServerProfile(
        toolDescriptors: [_readTool('safe_read')],
      );
      final unknownTool = await profile.handleHttpRequest(
        httpMethod: 'POST',
        headers: const {
          'MCP-Protocol-Version': '2026-07-28',
          'Mcp-Method': 'tools/call',
          'Mcp-Name': 'does_not_exist',
        },
        jsonRpcBody: const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'does_not_exist',
            'arguments': <String, Object?>{},
          },
        },
      );
      expect(unknownTool.statusCode, 404);

      final smuggledParam = await profile.handleHttpRequest(
        httpMethod: 'POST',
        headers: const {
          'MCP-Protocol-Version': '2026-07-28',
          'Mcp-Method': 'tools/call',
          'Mcp-Name': 'safe_read',
        },
        jsonRpcBody: const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'safe_read',
            'arguments': {'id': '1'},
            'tenantId': 'evil-tenant',
          },
        },
      );
      expect(smuggledParam.statusCode, 400);

      // Injectable descriptorPolicyHook allows custom host metadata policy.
      var hookCalled = false;
      StatelessMcpServerProfile(
        toolDescriptors: [_readTool('hook_tool')],
        descriptorPolicyHook: (descriptor, sideEffect) {
          hookCalled = true;
          expect(sideEffect, 'read');
        },
      );
      expect(hookCalled, isTrue);
    });
  });
}
