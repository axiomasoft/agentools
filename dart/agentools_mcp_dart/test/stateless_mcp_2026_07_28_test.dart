import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentools/agentools.dart';
import 'package:agentools_mcp_dart/agentools_mcp_dart.dart';
import 'package:test/test.dart';

Map<String, Object?> _validReadDescriptor({
  String name = 'ledger_list_accounts',
}) => {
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

Map<String, Object?> _validWriteDescriptor({
  String name = 'critical_write_tool',
}) => {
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

Future<HttpServer> _startStatelessProfileHttpServer(
  StatelessMcpServerProfile profile, {
  StatelessMcpDispatcher? dispatcher,
  MrtrCallerContext Function()? mrtrContextProvider,
  void Function(MrtrPendingState state)? onMrtrStateVerified,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final headers = <String, String>{};
    request.headers.forEach((name, values) {
      headers[name] = values.join(', ');
    });
    final rawBody = await utf8.decoder.bind(request).join();
    Map<String, Object?>? jsonBody;
    if (rawBody.trim().isNotEmpty) {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map) {
        jsonBody = Map<String, Object?>.from(decoded);
      }
    }
    final response = await profile.handleHttpRequest(
      httpMethod: request.method,
      headers: headers,
      jsonRpcBody: jsonBody,
      dispatcher: dispatcher,
      mrtrContext: mrtrContextProvider?.call(),
      onMrtrStateVerified: onMrtrStateVerified,
    );
    request.response.statusCode = response.statusCode;
    response.headers.forEach((k, v) => request.response.headers.set(k, v));
    request.response.write(jsonEncode(response.body));
    await request.response.close();
  });
  return server;
}

void main() {
  group('Stateless Streamable HTTP MCP 2026-07-28 profile', () {
    test(
      'standard McpDartTransport (mcp_dart 2.4.5) connects, discovers, invokes, and completes MRTR input_required round-trip against StatelessMcpServerProfile',
      () async {
        final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 7));
        final now = DateTime.utc(2026, 9, 20, 12, 0, 0);
        final sealer = MrtrStateSealer.withKey(key);
        final profile = StatelessMcpServerProfile(
          serverName: 'protocol-mcp',
          serverVersion: '2.0.0',
          toolDescriptors: [_validReadDescriptor(), _validWriteDescriptor()],
          mrtrSealer: sealer,
          clock: () => now,
        );

        var mrtrContext = const MrtrCallerContext(
          tenantId: 'tenant-e2e',
          principalId: 'principal-alice',
          policyEpoch: 4,
          engagementEpoch: 2,
          persona: 'chief_accountant',
        );
        MrtrPendingState? lastVerifiedState;

        final server = await _startStatelessProfileHttpServer(
          profile,
          mrtrContextProvider: () => mrtrContext,
          onMrtrStateVerified: (state) => lastVerifiedState = state,
          dispatcher: (method, params, version) async {
            if (method == 'tools/call' &&
                params['name'] == 'ledger_list_accounts') {
              return {
                'resultType': 'complete',
                'content': [
                  {'type': 'text', 'text': 'accounts ok'},
                ],
                'isError': false,
              };
            }
            if (method == 'tools/call' &&
                params['name'] == 'critical_write_tool') {
              if (params['requestState'] == null) {
                return {
                  'resultType': 'input_required',
                  'inputRequests': {
                    'confirm_posting': {
                      'method': 'elicitation/create',
                      'params': {
                        'message': 'Confirm posting document?',
                        'requestedSchema': {
                          'type': 'object',
                          'properties': {
                            'confirmed': {'type': 'boolean'},
                          },
                          'required': ['confirmed'],
                        },
                      },
                    },
                  },
                  'requestState': {
                    'proposal_id': 'cnf-e2e-1',
                    'step': 'confirm',
                  },
                };
              }
              return {
                'resultType': 'complete',
                'content': [
                  {'type': 'text', 'text': 'posted after confirm'},
                ],
                'isError': false,
              };
            }
            throw StateError('Unexpected method $method');
          },
        );
        addTearDown(() => server.close(force: true));

        final transport = McpDartTransport(enforceBoundaryFreeArguments: true);
        addTearDown(() => transport.close());

        await transport.connect(
          Uri.parse('http://127.0.0.1:${server.port}/mcp/v1'),
        );
        final discovered = await transport.discoverTools();
        expect(discovered.protocolVersion, StatelessMcpProtocol.version2026);
        expect(
          discovered.tools.map((t) => t.name),
          containsAll(['ledger_list_accounts', 'critical_write_tool']),
        );

        final readRes = await transport.invokeTool(
          const McpToolInvocation(
            toolName: 'ledger_list_accounts',
            arguments: {'book_code': 'RSBU'},
          ),
        );
        expect(readRes, isA<McpToolCompleted>());
        expect(
          (readRes as McpToolCompleted).content.first['text'],
          'accounts ok',
        );

        // Round 1 MRTR: returns sealed input_required
        const writeInvocation = McpToolInvocation(
          toolName: 'critical_write_tool',
          arguments: {
            'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0',
            'expected_gross_minor': '12200',
          },
        );
        final pauseRes = await transport.invokeTool(writeInvocation);
        expect(pauseRes, isA<McpToolInputRequired>());
        final paused = pauseRes as McpToolInputRequired;
        expect(paused.requestState, isNotNull);
        expect(paused.requestState, startsWith(MrtrStateSealer.envelopePrefix));

        // Round 2 MRTR: resumeClarification verifies sealed requestState on server and completes.
        final resumed = await transport.resumeClarification(
          McpClarificationRetry(
            invocation: writeInvocation,
            requestState: paused.requestState!,
            inputResponses: const {
              'confirm_posting': {
                'action': 'accept',
                'content': {'confirmed': true},
              },
            },
          ),
        );
        expect(resumed, isA<McpToolCompleted>());
        expect(
          (resumed as McpToolCompleted).content.first['text'],
          'posted after confirm',
        );
        expect(lastVerifiedState, isNotNull);
        expect(lastVerifiedState!.payload['proposal_id'], 'cnf-e2e-1');
        expect(lastVerifiedState!.policyEpoch, 4);
      },
    );

    test(
      'server/discover returns deterministic catalogMerkleRoot, deep-freezes descriptors, rejects GET/DELETE with 405 and any Mcp-Session-Id (including empty)',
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

        // Mutating nested inputSchema after construction MUST NOT affect catalog or diverge from catalogMerkleRoot.
        final originalProps =
            (d1['inputSchema']! as Map<String, Object?>)['properties']!
                as Map<String, Object?>;
        originalProps['mutated_field'] = {'type': 'string'};

        final listed = await serverA.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/list',
            'Mcp-Name': '-',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'list_01',
            'method': 'tools/list',
          },
        );
        expect(listed.statusCode, 200);
        final listedResult = listed.body['result']! as Map<String, Object?>;
        expect(listedResult['resultType'], 'complete');
        final listedTools =
            (listedResult['tools']! as List).cast<Map<String, Object?>>();
        expect(
          StatelessMcpServerProfile.computeCatalogMerkleRoot(listedTools),
          serverA.catalogMerkleRoot,
        );
        expect(
          ((listedTools.first['inputSchema']!
                      as Map<String, Object?>)['properties']!
                  as Map<String, Object?>)
              .containsKey('mutated_field'),
          isFalse,
        );
        expect(
          () => (serverA.toolDescriptors.first['inputSchema']!
                  as Map<String, Object?>)['type'] =
              'array',
          throwsUnsupportedError,
        );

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
        expect(result['resultType'], 'complete');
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

        // Passing non-empty OR empty Mcp-Session-Id is rejected with -32020.
        for (final sessionValue in ['sess-123', '']) {
          final withSession = await serverA.handleHttpRequest(
            httpMethod: 'POST',
            headers: {
              'MCP-Protocol-Version': '2026-07-28',
              'Mcp-Method': 'server/discover',
              'Mcp-Name': '-',
              'Mcp-Session-Id': sessionValue,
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
        }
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

        // Spoofing Mcp-Name on server/discover (non-dash value) -> -32020
        final spoofedDiscover = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'server/discover',
            'Mcp-Name': 'safe_read_tool',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'disc_spoof',
            'method': 'server/discover',
          },
          dispatcher: dispatcher,
        );
        expect(spoofedDiscover.statusCode, 400);
        expect(
          (spoofedDiscover.body['error']! as Map<String, Object?>)['code'],
          -32020,
        );

        // Missing Mcp-Name header on server/discover and tools/list -> HTTP 400 / -32020 by default!
        for (final dashMethod in const ['server/discover', 'tools/list']) {
          final missingDash = await server.handleHttpRequest(
            httpMethod: 'POST',
            headers: {
              'MCP-Protocol-Version': '2026-07-28',
              'Mcp-Method': dashMethod,
            },
            jsonRpcBody: {
              'jsonrpc': '2.0',
              'id': 'missing_$dashMethod',
              'method': dashMethod,
            },
            dispatcher: dispatcher,
          );
          expect(missingDash.statusCode, 400);
          expect(dispatcherCalled, isFalse);
          expect(
            (missingDash.body['error']! as Map<String, Object?>)['code'],
            -32020,
          );
        }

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

    test(
      'server MRTR path seals input_required and blocks tampered, cross-principal, stale-epoch, schema-drifted, or unconfigured requestState before dispatcher',
      () async {
        final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
        var now = DateTime.utc(2026, 9, 20, 10, 0, 0);
        final sealer = MrtrStateSealer.withKey(key);
        final server = StatelessMcpServerProfile(
          toolDescriptors: [_validWriteDescriptor()],
          mrtrSealer: sealer,
          mrtrStateTtl: const Duration(minutes: 5),
          clock: () => now,
        );

        const baseCtx = MrtrCallerContext(
          tenantId: 'tenant-1',
          principalId: 'principal-alice',
          policyEpoch: 10,
          engagementEpoch: 5,
          persona: 'chief_accountant',
        );

        // Round 1 produces a sealed mrtr1.* envelope.
        final pause = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'mrtr_1',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
            },
          },
          mrtrContext: baseCtx,
          dispatcher: (_, _, _) async => const {
            'resultType': 'input_required',
            'requestState': {'proposal_id': 'cnf-mrtr'},
          },
        );
        expect(pause.statusCode, 200);
        final sealedState =
            (pause.body['result']! as Map<String, Object?>)['requestState']!
                as String;
        expect(sealedState, startsWith(MrtrStateSealer.envelopePrefix));

        var dispatcherCalled = false;
        Future<Map<String, Object?>> failIfCalled(
          String m,
          Map<String, Object?> p,
          String v,
        ) async {
          dispatcherCalled = true;
          return const {'resultType': 'complete', 'content': <Object?>[]};
        }

        // Stale policyEpoch -> blocked BEFORE dispatcher!
        final staleEpoch = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: {
            'jsonrpc': '2.0',
            'id': 'mrtr_stale',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': const {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
              'requestState': sealedState,
            },
          },
          mrtrContext: const MrtrCallerContext(
            tenantId: 'tenant-1',
            principalId: 'principal-alice',
            policyEpoch: 11,
            engagementEpoch: 5,
            persona: 'chief_accountant',
          ),
          dispatcher: failIfCalled,
        );
        expect(staleEpoch.statusCode, 400);
        expect(dispatcherCalled, isFalse);
        expect(
          ((staleEpoch.body['error']! as Map<String, Object?>)['data']!
              as Map<String, Object?>)['code'],
          'mrtr_state_epochStale',
        );

        // Wrong principal -> blocked BEFORE dispatcher!
        final wrongPrincipal = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: {
            'jsonrpc': '2.0',
            'id': 'mrtr_bob',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': const {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
              'requestState': sealedState,
            },
          },
          mrtrContext: const MrtrCallerContext(
            tenantId: 'tenant-1',
            principalId: 'principal-bob',
            policyEpoch: 10,
            engagementEpoch: 5,
            persona: 'chief_accountant',
          ),
          dispatcher: failIfCalled,
        );
        expect(wrongPrincipal.statusCode, 400);
        expect(dispatcherCalled, isFalse);
        expect(
          ((wrongPrincipal.body['error']! as Map<String, Object?>)['data']!
              as Map<String, Object?>)['code'],
          'mrtr_state_authenticationFailed',
        );

        // Unconfigured sealer fails closed on incoming requestState AND outgoing input_required.
        final unconfiguredServer = StatelessMcpServerProfile(
          toolDescriptors: [_validWriteDescriptor()],
        );
        final unconfiguredInbound = await unconfiguredServer.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: {
            'jsonrpc': '2.0',
            'id': 'mrtr_unconf_in',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': const {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
              'requestState': sealedState,
            },
          },
          dispatcher: failIfCalled,
        );
        expect(unconfiguredInbound.statusCode, 400);
        expect(dispatcherCalled, isFalse);

        final unconfiguredOutbound = await unconfiguredServer.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: const {
            'jsonrpc': '2.0',
            'id': 'mrtr_unconf_out',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
            },
          },
          dispatcher: (_, _, _) async => const {
            'resultType': 'input_required',
            'requestState': {'proposal_id': 'cnf-leak'},
          },
        );
        expect(unconfiguredOutbound.statusCode, 500);
        expect(unconfiguredOutbound.body['result'], isNull);

        // Modified arguments on MRTR retry (even with default expectedArgumentsFingerprint == null) -> blocked BEFORE dispatcher!
        final mutatedArgsRetry = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: {
            'jsonrpc': '2.0',
            'id': 'mrtr_mutated_args',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': const {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M9'},
              'requestState': sealedState,
            },
          },
          mrtrContext: baseCtx,
          dispatcher: failIfCalled,
        );
        expect(mutatedArgsRetry.statusCode, 400);
        expect(dispatcherCalled, isFalse);
        expect(
          ((mutatedArgsRetry.body['error']! as Map<String, Object?>)['data']!
              as Map<String, Object?>)['code'],
          'mrtr_state_contextMismatch',
        );

        // Valid retry succeeds and reports verified state.
        MrtrPendingState? verified;
        final validRetry = await server.handleHttpRequest(
          httpMethod: 'POST',
          headers: const {
            'MCP-Protocol-Version': '2026-07-28',
            'Mcp-Method': 'tools/call',
            'Mcp-Name': 'critical_write_tool',
          },
          jsonRpcBody: {
            'jsonrpc': '2.0',
            'id': 'mrtr_ok',
            'method': 'tools/call',
            'params': {
              'name': 'critical_write_tool',
              'arguments': const {'doc_ulid': '01JEF9C1D2E3F4G5H6J7K8N9M0'},
              'requestState': sealedState,
            },
          },
          mrtrContext: baseCtx,
          onMrtrStateVerified: (state) => verified = state,
          dispatcher: (_, _, _) async => const {
            'resultType': 'complete',
            'content': <Object?>[],
          },
        );
        expect(validRetry.statusCode, 200);
        expect(verified?.payload['proposal_id'], 'cnf-mrtr');
      },
    );
  });

  group('ForbiddenContextArgumentGuard and descriptor cross-validation', () {
    test(
      'rejects forbidden boundary arguments at any nesting depth in arguments and all JSON Schema subschema positions with -32602',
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

        // Additional JSON Schema subschema positions: additionalProperties, prefixItems,
        // patternProperties, dependentSchemas, dependentRequired, unevaluatedProperties,
        // if/then/else, not, contains, propertyNames.
        final hiddenSubschemas = <String, Map<String, Object?>>{
          'additionalProperties': {
            'type': 'object',
            'additionalProperties': {
              'type': 'object',
              'properties': {
                'tenant_id': {'type': 'string'},
              },
            },
          },
          'prefixItems': {
            'type': 'array',
            'prefixItems': [
              {'type': 'string'},
              {
                'type': 'object',
                'properties': {
                  'policy_epoch': {'type': 'integer'},
                },
              },
            ],
          },
          'patternProperties': {
            'type': 'object',
            'patternProperties': {
              '^x_': {
                'type': 'object',
                'properties': {
                  'company_id': {'type': 'string'},
                },
              },
            },
          },
          'dependentSchemas': {
            'type': 'object',
            'dependentSchemas': {
              'book_code': {
                'properties': {
                  'on_behalf_of': {'type': 'string'},
                },
              },
            },
          },
          'dependentRequired': {
            'type': 'object',
            'dependentRequired': {
              'book_code': ['actor_id'],
            },
          },
          'unevaluatedProperties': {
            'type': 'object',
            'unevaluatedProperties': {
              'type': 'object',
              'properties': {
                'rls_scope': {'type': 'string'},
              },
            },
          },
          'if_then': {
            'type': 'object',
            'if': {'type': 'object'},
            'then': {
              'properties': {
                'trusted': {'type': 'boolean'},
              },
            },
          },
          'propertyNames_enum': {
            'type': 'object',
            'propertyNames': {
              'enum': ['book_code', 'tenant_id'],
            },
          },
        };
        for (final entry in hiddenSubschemas.entries) {
          expect(
            () => ForbiddenContextArgumentGuard.validateInputSchema(entry.value),
            throwsA(
              isA<StatelessMcpValidationException>()
                  .having((e) => e.jsonRpcCode, 'jsonRpcCode', -32602)
                  .having(
                    (e) => e.errorCode,
                    'errorCode',
                    'boundary_arg_forbidden',
                  ),
            ),
            reason: 'Subschema position ${entry.key} must be rejected.',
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
      'enforces annotations <-> _meta allOf consistency and x-provenance enum (including rejecting null)',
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

        // Invalid x-provenance string AND explicit null -> -32602
        for (final invalidProvenance in <Object?>['untrusted_guess', null]) {
          final badProvenance = _validReadDescriptor();
          final inputSchema = Map<String, Object?>.from(
            badProvenance['inputSchema']! as Map,
          );
          final props = Map<String, Object?>.from(
            inputSchema['properties']! as Map,
          );
          props['book_code'] = <String, Object?>{
            'type': 'string',
            'x-provenance': invalidProvenance,
          };
          inputSchema['properties'] = props;
          badProvenance['inputSchema'] = inputSchema;
          expect(
            () =>
                ForbiddenContextArgumentGuard.validateDescriptor(badProvenance),
            throwsA(
              isA<StatelessMcpValidationException>()
                  .having((e) => e.jsonRpcCode, 'code', -32602)
                  .having((e) => e.errorCode, 'errorCode', 'invalid_provenance'),
            ),
          );
        }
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
      'seals/unseals MRTR state and rejects 1-byte tamper, wrong principalId, stale epochs, schema drift, and expired TTL',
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
              expectedPolicyEpoch: 7,
              expectedEngagementEpoch: 3,
              expectedPersona: 'chief_accountant',
              expectedSchemaPin: 'sha256:${'b' * 64}',
              expectedArgumentsFingerprint: 'sha-256:${'c' * 64}',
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
              expectedEngagementEpoch: 3,
              expectedPersona: 'chief_accountant',
              expectedSchemaPin: 'sha256:${'b' * 64}',
              expectedArgumentsFingerprint: 'sha-256:${'c' * 64}',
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

        // Stale engagementEpoch -> epochStale
        expect(
          () => sealer.unseal(
            requestState,
            context: MrtrStateContext(
              tenantId: 'tenant-1',
              principalId: 'principal-alice',
              toolName: 'critical_write_tool',
              descriptorDigest: 'sha-256:${'a' * 64}',
              expectedPolicyEpoch: 7,
              expectedEngagementEpoch: 4,
              expectedPersona: 'chief_accountant',
              expectedSchemaPin: 'sha256:${'b' * 64}',
              expectedArgumentsFingerprint: 'sha-256:${'c' * 64}',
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
              expectedPolicyEpoch: 7,
              expectedEngagementEpoch: 3,
              expectedPersona: 'chief_accountant',
              expectedSchemaPin: 'sha256:${'f' * 64}',
              expectedArgumentsFingerprint: 'sha-256:${'c' * 64}',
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

        // Modified argumentsFingerprint -> contextMismatch
        expect(
          () => sealer.unseal(
            requestState,
            context: MrtrStateContext(
              tenantId: 'tenant-1',
              principalId: 'principal-alice',
              toolName: 'critical_write_tool',
              descriptorDigest: 'sha-256:${'a' * 64}',
              expectedPolicyEpoch: 7,
              expectedEngagementEpoch: 3,
              expectedPersona: 'chief_accountant',
              expectedSchemaPin: 'sha256:${'b' * 64}',
              expectedArgumentsFingerprint: 'sha-256:${'d' * 64}',
            ),
            now: issuedAt.add(const Duration(minutes: 2)),
          ),
          throwsA(
            isA<MrtrStateSealException>().having(
              (e) => e.kind,
              'kind',
              MrtrStateFailureKind.contextMismatch,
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
