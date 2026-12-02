import 'dart:io';

import 'package:agentools/agentools.dart';
import 'package:agentools_mcp_dart/agentools_mcp_dart.dart';
import 'package:mcp_dart/mcp_dart.dart' show ErrorCode, McpError;
import 'package:test/test.dart';

import 'support/mock_mcp_server.dart';

void main() {
  group('McpDartTransport', () {
    late HttpServer server;
    late McpDartTransport transport;
    late List<String> mockLog;

    setUp(() async {
      mockLog = <String>[];
      server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-result.json',
        callToolFixturePath: 'test/fixtures/call-tool-result.json',
        requestLog: mockLog,
      );
      transport = McpDartTransport();
      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));
    });

    tearDown(() async {
      await transport.close();
      await server.close(force: true);
    });

    test('connect uses server/discover without initialize', () async {
      final discover = await transport.discoverTools();
      expect(discover.protocolVersion, '2026-07-28');
      expect(discover.tools, isNotEmpty);
      expect(discover.tools.first.name, 'agentools.smoke');

      await transport.invokeTool(
        const McpToolInvocation(
          toolName: 'agentools.smoke',
          arguments: {'probe': 'p8.12'},
        ),
      );

      expect(
        mockLog.where((line) => line.contains('server/discover')),
        isNotEmpty,
      );
      expect(mockLog.where((line) => line.contains('tools/call')), isNotEmpty);
      expect(mockLog.where((line) => line.contains('initialize')), isEmpty);
    });

    test('oversized arguments fail before sending tools/call', () async {
      final result = await transport.invokeTool(
        McpToolInvocation(
          toolName: 'agentools.smoke',
          arguments: {'_meta': 'é' * 131072},
        ),
      );
      final completed = result as McpToolCompleted;
      expect(completed.isError, isTrue);
      expect(
        completed.structuredContent?['code'],
        'agentools.budget.limit_exceeded',
      );
      expect(mockLog.where((line) => line.contains('tools/call')), isEmpty);
    });

    test('invokeTool returns complete result', () async {
      final result = await transport.invokeTool(
        const McpToolInvocation(
          toolName: 'agentools.smoke',
          arguments: {'probe': 'p8.12'},
        ),
      );
      final completed = result as McpToolCompleted;
      expect(completed.isError, isFalse);
      expect(completed.content.first['text'], contains('tools/call ok'));
    });

    test('retries a supported version after an explicit rejection', () async {
      await transport.close();
      await server.close(force: true);
      mockLog.clear();
      server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-result.json',
        callToolFixturePath: 'test/fixtures/call-tool-result.json',
        requestLog: mockLog,
        rejectFirstDiscovery: true,
      );
      transport = McpDartTransport();

      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));

      expect(
        mockLog.where((line) => line.contains('server/discover')).length,
        2,
      );
    });

    test('reports the negotiated version, not the first advertised', () async {
      await transport.close();
      await server.close(force: true);
      server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-multi-version.json',
        callToolFixturePath: 'test/fixtures/call-tool-result.json',
      );
      transport = McpDartTransport();
      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));

      final discover = await transport.discoverTools();

      expect(discover.protocolVersion, '2026-07-28');
    });

    test('a slow tools/call fails after the request timeout', () async {
      await transport.close();
      await server.close(force: true);
      server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-result.json',
        callToolFixturePath: 'test/fixtures/call-tool-result.json',
        callToolDelay: const Duration(seconds: 5),
      );
      transport = McpDartTransport(
        requestTimeout: const Duration(milliseconds: 200),
      );
      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));
      final watch = Stopwatch()..start();

      await expectLater(
        transport.invokeTool(
          const McpToolInvocation(toolName: 'agentools.smoke', arguments: {}),
        ),
        throwsA(
          isA<McpError>().having(
            (error) => error.code,
            'code',
            ErrorCode.requestTimeout.value,
          ),
        ),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    });

    test('rejects a non-positive request timeout', () {
      expect(
        () => McpDartTransport(requestTimeout: Duration.zero),
        throwsArgumentError,
      );
    });

    test('treats an omitted tools/call result type as complete', () async {
      await transport.close();
      await server.close(force: true);
      server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-result.json',
        callToolFixturePath: 'test/fixtures/call-tool-result-no-type.json',
      );
      transport = McpDartTransport();
      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));

      final result = await transport.invokeTool(
        const McpToolInvocation(toolName: 'agentools.smoke', arguments: {}),
      );

      final completed = result as McpToolCompleted;
      expect(completed.content.first['text'], 'default complete');
    });
  });
}
