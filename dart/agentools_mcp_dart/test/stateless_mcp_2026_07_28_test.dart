import 'dart:convert';
import 'dart:typed_data';

import 'package:agentools_mcp_dart/agentools_mcp_dart.dart';
import 'package:test/test.dart';

Map<String, Object?> _validReadDescriptor({String name = 'ledger_list_accounts'}) => {
  'name': name,
  'description':
      'Purpose: List ledger accounts in chart.\n'
      'Call when: User requests account balances.\n'
      'Required arguments: book_code.\n'
      'Example: {"book_code":"RSBU"}',
  'inputSchema': {
    r'$schema': 'https://json-schema.org/draft/2020-12/schema',
    'type': 'object',
    'additionalProperties': false,
    'required': ['book_code'],
    'properties': {
      'book_code': {
        'type': 'string',
        'x-provenance': 'enum_closed',
        'enum': ['RSBU', 'MGMT'],
      },
      'organization_name': {
        'type': 'string',
        'x-provenance': 'llm_free',
      },
      'accounting_date': {
        'type': 'string',
        'x-provenance': 'optimistic_assertion',
      },
      'doc_ulid': {
        'type': 'string',
        'x-provenance': 'server_resolved',
      },
    },
  },
  'annotations': {
    'title': 'List accounts',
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

Map<String, Object?> _validWriteDescriptor({String name = 'critical_write_tool'}) => {
  'name': name,
  'description':
      'Purpose: Post a primary document.\n'
      'Call when: Posting a validated draft.\n'
      'Required arguments: doc_ulid, expected_gross_minor.\n'
      'Example: {"doc_ulid":"01JEF9C1D2E3F4G5H6J7K8N9M0","expected_gross_minor":"12200"}',
  'inputSchema': {
    r'$schema': 'https://json-schema.org/draft/2020-12/schema',
    'type': 'object',
    'additionalProperties': false,
    'required': ['doc_ulid', 'expected_gross_minor'],
    'properties': {
      'doc_ulid': {
        'type': 'string',
        'x-provenance': 'server_resolved',
      },
      'expected_gross_minor': {
        'type': 'string',
        'x-provenance': 'optimistic_assertion',
      },
    },
  },
  'annotations': {
    'title': 'Post primary document',
    'readOnlyHint': false,
    'destructiveHint': false,
    'idempotentHint': true,
    'openWorldHint': false,
  },
  '_meta': {
    'dev.agentools/action': {
      'sideEffect': 'write',
      'confirmation': 'confirm',
      'idempotentCommit': true,
    },
  },
};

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

void main() {
  group('Stateless Streamable HTTP MCP 2026-07-28 profile', () {
    test(
      'server/discover returns deterministic catalogMerkleRoot and GET/DELETE return 405 without Mcp-Session-Id',
      () async {
        final d1 = _validReadDescriptor(name: 'alpha_read_tool');
        final d2 = _validWriteDescriptor(name: 'beta_write_tool');

        final serverA = StatelessMcpServerProfile(
          serverName: 'protocol-mcp',
          serverVersion: '2.0.0',
          toolDescriptors: [d1, d2],
        );
        final serverB = StatelessMcpServerProfile(
          serverName: 'protocol-mcp',
          serverVersion: '2.0.0',
          toolDescriptors: [d2, d1],
        );

        expect(serverA.catalogMerkleRoot, startsWith('sha256:'));
        expect(serverA.catalogMerkleRoot.length, 'sha256:'.length + 64);
        expect(serverA.catalogMerkleRoot, serverB.catalogMerkleRoot);

        final discover = await serverA.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'disc_01',
            'method': 'server/discover',
          },
        );

        expect(discover.statusCode, 200);
        expect(
          discover.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('mcp-session-id')),
        );
        final result = discover.body['result']! as Map<String, Object?>;
        expect(result['protocolVersion'], '2026-07-28');
        expect(result['supportedVersions'], ['2026-07-28', '2025-11-25']);
        expect(result['agentools'], {'specRev': 'v1', 'declaredLevel': 'L3'});
        expect(result['catalogMerkleRoot'], serverA.catalogMerkleRoot);
        expect(result['ttlMs'], 300000);
        expect(result['cacheScope'], 'private');

        for (final forbiddenMethod in ['GET', 'DELETE']) {
          final rejected = await serverA.handleHttpRequest(
            httpMethod: forbiddenMethod,
            headers: const {'MCP-Protocol-Version': '2026-07-28'},
          );
          expect(rejected.statusCode, 405);
          expect(rejected.headers['allow'], 'POST');
          expect(
            rejected.headers.keys.map((k) => k.toLowerCase()),
            isNot(contains('mcp-session-id')),
          );
        }

        // Passing Mcp-Session-Id is rejected with -32020.
        final withSession = await serverA.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': '-',
            'Mcp-Session-Id': 'sess-123',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'disc_sess',
            'method': 'server/discover',
          },
        );
        expect(withSession.statusCode, 400);
        final err = withSession.body['error']! as Map<String, Object?>;
        expect(err['code'], StatelessMcpProtocol.errorHeaderMismatch);
      },
    );

    test(
      'header spoofing returns -32020 HeaderMismatch and unsupported version returns -32022 before dispatcher',
      () async {
        final server = StatelessMcpServerProfile(
          toolDescriptors: [_validWriteDescriptor()],
        );
        var dispatcherCalled = false;
        Future<Map<String, Object?>> dispatcher(
          String method,
          Map<String, Object?> params,
          String version,
        ) async {
          dispatcherCalled = true;
          return const {'resultType': 'complete', 'content': <Object?>[]};
        }

        // Spoofing Mcp-Name: safe_read_tool vs body critical_write_tool
        final spoofed = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'safe_read_tool',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
            },
          },
          dispatcher: dispatcher,
        );
        expect(spoofed.statusCode, 400);
        expect(dispatcherCalled, isFalse);
        final spoofErr = spoofed.body['error']! as Map<String, Object?>;
        expect(spoofErr['code'], -32020);
        expect(spoofErr['message'], 'HeaderMismatch');

        // Unsupported protocol version 2024-11-05 -> -32022
        final oldVersion = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2024-11-05',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'server/discover',
          },
          dispatcher: dispatcher,
        );
        expect(oldVersion.statusCode, 400);
        expect(dispatcherCalled, isFalse);
        final verErr = oldVersion.body['error']! as Map<String, Object?>;
        expect(verErr['code'], -32022);
        expect(verErr['message'], 'UnsupportedProtocolVersion');

        // Matching resources/read header vs mismatch
        final badResource = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'resources/read',
            'Mcp-Name': 'mcp://exports/a',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'resources/read',
            'params': {'uri': 'mcp://exports/b'},
          },
          dispatcher: dispatcher,
        );
        expect(badResource.statusCode, 400);
        expect(dispatcherCalled, isFalse);
        expect(
          (badResource.body['error']! as Map<String, Object?>)['code'],
          -32020,
        );
      },
    );

    test(
      '12-month stateless compatibility shim serves 2025-11-25 initialize with 0 session allocations and deprecation counter',
      () async {
        final now = DateTime.utc(2026, 8, 1);
        final server = StatelessMcpServerProfile(
          toolDescriptors: [_validReadDescriptor()],
          legacy2025ShimExpiresAt: DateTime.utc(2027, 7, 28),
          clock: () => now,
        );

        final init = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2025-11-25',
            'Mcp-Method': 'initialize',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'init_1',
            'method': 'initialize',
          },
        );
        expect(init.statusCode, 200);
        expect(server.activeSessionCount, 0);
        expect(server.legacy2025ShimCalls, 1);
        expect(
          init.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('mcp-session-id')),
        );

        final notif = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2025-11-25',
            'Mcp-Method': 'notifications/initialized',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': null,
            'method': 'notifications/initialized',
          },
        );
        expect(notif.statusCode, 200);
        expect(server.activeSessionCount, 0);
        expect(server.legacy2025ShimCalls, 2);

        // initialize is rejected on 2026-07-28.
        final rejected2026 = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'initialize',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'init_2',
            'method': 'initialize',
          },
        );
        expect(rejected2026.statusCode, 400);
        expect(
          (rejected2026.body['error']! as Map<String, Object?>)['code'],
          -32022,
        );
      },
    );
  });

  group('ForbiddenContextArgumentGuard and descriptor cross-validation', () {
    test(
      'rejects forbidden boundary arguments at any nesting depth in arguments and inputSchema with -32602',
      () async {
        final forbiddenCases = <String, Object?>{
          'tenant_id': 't-1',
          'subject_id': 'sub-1',
          'company_id': 'c-1',
          'on_behalf_of': 'boss',
          'policy_epoch': 42,
          'trusted': true,
          'org_id': 'org-1',
          'actor_id': 'act-1',
          'persona': 'cfo',
          'rls_scope': 'all',
          'impersonate_user': 'root',
          'placement_epoch': 9,
          'tenantId': 't-camel',
          'onBehalfOf': 'boss-camel',
        };

        final server = StatelessMcpServerProfile(
          toolDescriptors: [_validWriteDescriptor()],
        );

        for (final entry in forbiddenCases.entries) {
          // 1. Top-level argument
          expect(
            () => ForbiddenContextArgumentGuard.validateArguments({
              entry.key: entry.value,
            }),
            throwsA(
              isA<StatelessMcpValidationException>()
                  .having((e) => e.jsonRpcCode, 'jsonRpcCode', -32602)
                  .having(
                    (e) => e.errorCode,
                    'errorCode',
                    'boundary_arg_forbidden',
                  ),
            ),
            reason: 'Top-level ${entry.key} must be rejected.',
          );

          // 2. Deeply nested argument inside list/object
          final response = await server.handleHttpRequest(
            httpMethod: 'POST',
            headers: const {
              'MCP-Protocol-Version': '2026-07-28',
              'Mcp-Method': 'tools/call',
              'Mcp-Name': 'critical_write_tool',
            },
            jsonRpcBody: {
              'jsonrpc': '2.0',
              'id': 'nest_${entry.key}',
              'method': 'tools/call',
              'params': {
                'name': 'critical_write_tool',
                'arguments': {
                  'lines': [
                    {
                      'nested': {entry.key: entry.value},
                    },
                  ],
                },
              },
            },
            dispatcher: (_, _, _) async => throw StateError('must not run'),
          );
          expect(response.statusCode, 400);
          final err = response.body['error']! as Map<String, Object?>;
          expect(err['code'], -32602);
          expect(
            (err['data']! as Map<String, Object?>)['code'],
            'boundary_arg_forbidden',
          );

          // 3. Nested inside inputSchema.properties
          expect(
            () => ForbiddenContextArgumentGuard.validateInputSchema({
              'type': 'object',
              'properties': {
                'filter': {
                  'type': 'object',
                  'properties': {
                    entry.key: {'type': 'string'},
                  },
                },
              },
            }),
            throwsA(
              isA<StatelessMcpValidationException>()
                  .having((e) => e.jsonRpcCode, 'jsonRpcCode', -32602)
                  .having(
                    (e) => e.errorCode,
                    'errorCode',
                    'boundary_arg_forbidden',
                  ),
            ),
            reason: 'Nested schema property ${entry.key} must be rejected.',
          );
        }

        // Benign lookalikes must pass token-boundary checks.
        expect(
          () => ForbiddenContextArgumentGuard.validateArguments({
            'organization_name': 'Northwind',
            'category': 'hardware',
            'accounting_date': '2026-04-30',
            'cost_account': '44.01',
            'origin_code': 'RU',
          }),
          returnsNormally,
        );
      },
    );

    test(
      'enforces annotations <-> _meta allOf consistency and x-provenance enum',
      () {
        // Desync: read sideEffect with readOnlyHint == false -> -32602
        final badRead = _validReadDescriptor();
        (badRead['annotations']! as Map<String, Object?>)['readOnlyHint'] =
            false;
        expect(
          () => ForbiddenContextArgumentGuard.validateDescriptor(badRead),
          throwsA(
            isA<StatelessMcpValidationException>().having(
              (e) => e.jsonRpcCode,
              'code',
              -32602,
            ),
          ),
        );

        // Desync: write sideEffect with readOnlyHint == true -> -32602
        final badWrite = _validWriteDescriptor();
        (badWrite['annotations']! as Map<String, Object?>)['readOnlyHint'] =
            true;
        expect(
          () => ForbiddenContextArgumentGuard.validateDescriptor(badWrite),
          throwsA(
            isA<StatelessMcpValidationException>().having(
              (e) => e.jsonRpcCode,
              'code',
              -32602,
            ),
          ),
        );

        // Desync: irreversible without destructiveHint == true -> -32602
        final badIrreversible = _validWriteDescriptor();
        ((badIrreversible['_meta']!
                    as Map<String, Object?>)['dev.agentools/action']!
                as Map<String, Object?>)['sideEffect'] =
            'irreversible';
        expect(
          () =>
              ForbiddenContextArgumentGuard.validateDescriptor(badIrreversible),
          throwsA(
            isA<StatelessMcpValidationException>().having(
              (e) => e.jsonRpcCode,
              'code',
              -32602,
            ),
          ),
        );

        // Desync: idempotentCommit == true with idempotentHint == false -> -32602
        final badIdempotent = _validWriteDescriptor();
        (badIdempotent['annotations']!
                as Map<String, Object?>)['idempotentHint'] =
            false;
        expect(
          () => ForbiddenContextArgumentGuard.validateDescriptor(badIdempotent),
          throwsA(
            isA<StatelessMcpValidationException>().having(
              (e) => e.jsonRpcCode,
              'code',
              -32602,
            ),
          ),
        );

        // Invalid x-provenance -> -32602
        final badProvenance = _validReadDescriptor();
        (((badProvenance['inputSchema']! as Map<String, Object?>)['properties']!
                    as Map<String, Object?>)['book_code']!
                as Map<String, Object?>)['x-provenance'] =
            'untrusted_guess';
        expect(
          () => ForbiddenContextArgumentGuard.validateDescriptor(badProvenance),
          throwsA(
            isA<StatelessMcpValidationException>().having(
              (e) => e.jsonRpcCode,
              'code',
              -32602,
            ),
          ),
        );
      },
    );
  });

  group('MrtrStateSealer AEAD envelope', () {
    test('ChaCha20Poly1305StateSealer matches RFC 8439 Section 2.8.2 vector', () {
      final key = _hexToBytes(
        '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f',
      );
      final nonce = _hexToBytes('070000004041424344454647');
      final aad = _hexToBytes('50515253c0c1c2c3c4c5c6c7');
      final plaintext = Uint8List.fromList(
        utf8.encode(
          "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.",
        ),
      );
      const expectedCiphertextHex =
          'd31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6'
          '3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36'
          '92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc'
          '3ff4def08e4b7a9de576d26586cec64b6116';
      const expectedTagHex = '1ae10b594f09e26a7e902ecbd0600691';

      final aead = ChaCha20Poly1305StateSealer(key);
      final sealed = aead.seal(plaintext: plaintext, aad: aad, nonce: nonce);

      final actualCt = sealed.sublist(12, sealed.length - 16);
      final actualTag = sealed.sublist(sealed.length - 16);
      expect(_bytesToHex(actualCt), expectedCiphertextHex);
      expect(_bytesToHex(actualTag), expectedTagHex);

      final opened = aead.open(sealed: sealed, aad: aad);
      expect(opened, plaintext);
    });

    test(
      'seals/unseals MRTR state and rejects 1-byte tamper, wrong principalId, stale epoch, schema drift, and expired TTL',
      () {
        final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
        final sealer = MrtrStateSealer.withKey(key);
        final issuedAt = DateTime.utc(2026, 9, 20, 10, 0, 0);
        final state = MrtrPendingState(
          tenantId: 'tenant-1',
          principalId: 'principal-alice',
          toolName: 'critical_write_tool',
          descriptorDigest: 'sha-256:${'a' * 64}',
          policyEpoch: 7,
          engagementEpoch: 3,
          persona: 'chief_accountant',
          schemaPin: 'sha256:${'b' * 64}',
          argumentsFingerprint: 'sha-256:${'c' * 64}',
          issuedAt: issuedAt,
          expiresAt: issuedAt.add(const Duration(minutes: 10)),
          payload: const {'proposal_id': 'cnf-123', 'step': 'confirm'},
        );

        final requestState = sealer.seal(state);
        expect(requestState, startsWith(MrtrStateSealer.envelopePrefix));

        final validContext = MrtrStateContext(
          tenantId: 'tenant-1',
          principalId: 'principal-alice',
          toolName: 'critical_write_tool',
          descriptorDigest: 'sha-256:${'a' * 64}',
          expectedPolicyEpoch: 7,
          expectedEngagementEpoch: 3,
          expectedPersona: 'chief_accountant',
          expectedSchemaPin: 'sha256:${'b' * 64}',
          expectedArgumentsFingerprint: 'sha-256:${'c' * 64}',
        );

        final recovered = sealer.unseal(
          requestState,
          context: validContext,
          now: issuedAt.add(const Duration(minutes: 2)),
        );
        expect(recovered.principalId, 'principal-alice');
        expect(recovered.policyEpoch, 7);
        expect(recovered.engagementEpoch, 3);
        expect(recovered.payload['proposal_id'], 'cnf-123');

        // 1-byte tamper in sealed payload -> AEAD authentication failure
        final b64 = requestState.substring(MrtrStateSealer.envelopePrefix.length);
        final padded = b64 + ('=' * ((4 - b64.length % 4) % 4));
        final rawBytes = Uint8List.fromList(base64Url.decode(padded));
        rawBytes[rawBytes.length - 5] ^= 0x01;
        final tampered =
            '${MrtrStateSealer.envelopePrefix}${base64Url.encode(rawBytes).replaceAll('=', '')}';

        expect(
          () => sealer.unseal(
            tampered,
            context: validContext,
            now: issuedAt.add(const Duration(minutes: 2)),
          ),
          throwsA(
            isA<MrtrStateSealException>().having(
              (e) => e.kind,
              'kind',
              MrtrStateFailureKind.authenticationFailed,
            ),
          ),
        );

        // Wrong principalId -> AEAD AAD authentication failure
        expect(
          () => sealer.unseal(
            requestState,
            context: MrtrStateContext(
              tenantId: 'tenant-1',
              principalId: 'principal-bob',
              toolName: 'critical_write_tool',
              descriptorDigest: 'sha-256:${'a' * 64}',
            ),
            now: issuedAt.add(const Duration(minutes: 2)),
          ),
          throwsA(
            isA<MrtrStateSealException>().having(
              (e) => e.kind,
              'kind',
              MrtrStateFailureKind.authenticationFailed,
            ),
          ),
        );

        // Stale policyEpoch -> epochStale
        expect(
          () => sealer.unseal(
            requestState,
            context: MrtrStateContext(
              tenantId: 'tenant-1',
              principalId: 'principal-alice',
              toolName: 'critical_write_tool',
              descriptorDigest: 'sha-256:${'a' * 64}',
              expectedPolicyEpoch: 8,
            ),
            now: issuedAt.add(const Duration(minutes: 2)),
          ),
          throwsA(
            isA<MrtrStateSealException>().having(
              (e) => e.kind,
              'kind',
              MrtrStateFailureKind.epochStale,
            ),
          ),
        );

        // Drifted schemaPin -> schemaDrift
        expect(
          () => sealer.unseal(
            requestState,
            context: MrtrStateContext(
              tenantId: 'tenant-1',
              principalId: 'principal-alice',
              toolName: 'critical_write_tool',
              descriptorDigest: 'sha-256:${'a' * 64}',
              expectedSchemaPin: 'sha256:${'f' * 64}',
            ),
            now: issuedAt.add(const Duration(minutes: 2)),
          ),
          throwsA(
            isA<MrtrStateSealException>().having(
              (e) => e.kind,
              'kind',
              MrtrStateFailureKind.schemaDrift,
            ),
          ),
        );

        // Expired TTL -> expired
        expect(
          () => sealer.unseal(
            requestState,
            context: validContext,
            now: issuedAt.add(const Duration(minutes: 11)),
          ),
          throwsA(
            isA<MrtrStateSealException>().having(
              (e) => e.kind,
              'kind',
              MrtrStateFailureKind.expired,
            ),
          ),
        );
      },
    );
  });
}
