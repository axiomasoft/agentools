import 'package:agentools/agentools.dart';
import 'package:agentools_mcp_dart/agentools_mcp_dart.dart';
import 'package:test/test.dart';

import 'support/mock_mcp_server.dart';

void main() {
  for (final cyclic in [false, true]) {
    test('discoverTools follows pages with cyclic=$cyclic', () async {
      final requests = <String?>[];
      final server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-result.json',
        toolPage: (cursor) {
          requests.add(cursor);
          final next = switch (cursor) {
            null => 'page2',
            'page2' => cyclic ? 'page2' : 'page3',
            'page3' => null,
            _ => throw StateError('Unexpected cursor'),
          };
          return {
            'resultType': 'complete',
            'ttlMs': 0,
            'cacheScope': 'public',
            'tools': [
              if (cursor != 'page3')
                {
                  'name': cursor ?? 'first',
                  'inputSchema': {'type': 'object'},
                },
            ],
            'nextCursor': ?next,
          };
        },
      );
      addTearDown(() => server.close(force: true));
      final McpTransport transport = McpDartTransport();
      addTearDown(transport.close);
      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));
      if (cyclic) {
        await expectLater(
          transport.discoverTools(),
          throwsA(isA<McpTransportMalformedResult>()),
        );
        expect(requests, [null, 'page2']);
      } else {
        final snapshot = await transport.discoverTools();
        expect(snapshot.tools.map((tool) => tool.name), ['first', 'page2']);
        expect(snapshot.nextCursor, isNull);
        expect(requests, [null, 'page2', 'page3']);
      }
    });
  }
}
