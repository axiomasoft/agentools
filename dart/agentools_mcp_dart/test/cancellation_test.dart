import 'dart:async';

import 'package:agentools/agentools.dart';
import 'package:agentools_mcp_dart/agentools_mcp_dart.dart';
import 'package:test/test.dart';

import 'support/mock_mcp_server.dart';

void main() {
  const invocation = McpToolInvocation(
    toolName: 'agentools.smoke',
    arguments: {},
  );
  for (final operation in ['invoke', 'resume', 'task']) {
    test('cancel an in-flight $operation request', () async {
      final received = Completer<void>();
      final release = Completer<void>();
      final server = await startMockMcpServer(
        discoverFixturePath: 'test/fixtures/discover-result.json',
        callToolFixturePath: 'test/fixtures/call-tool-result.json',
        beforeReply: (method) async {
          if (method == 'tools/call' || method == 'tasks/get') {
            received.complete();
            await release.future;
          }
        },
      );
      addTearDown(() => server.close(force: true));
      final McpTransport transport = McpDartTransport();
      addTearDown(transport.close);
      addTearDown(release.complete);
      await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));
      final token = McpCancellationToken();
      final pending = switch (operation) {
        'task' => transport.fetchTaskState('task', cancellation: token),
        'resume' => transport.resumeClarification(
          const McpClarificationRetry(
            invocation: invocation,
            requestState: 'state',
            inputResponses: {},
          ),
          cancellation: token,
        ),
        _ => transport.invokeTool(invocation, cancellation: token),
      };
      final check = expectLater(pending, throwsA(isA<McpTransportCancelled>()));
      await received.future.timeout(const Duration(seconds: 3));
      token.cancel();
      await check.timeout(const Duration(seconds: 3));
      await expectLater(
        transport.invokeTool(invocation, cancellation: token),
        throwsA(isA<McpTransportCancelled>()),
      );
    });
  }

  test('connection closure and protocol errors use core types', () async {
    final server = await startMockMcpServer(
      discoverFixturePath: 'test/fixtures/discover-result.json',
    );
    addTearDown(() => server.close(force: true));
    final McpTransport transport = McpDartTransport();
    await transport.connect(Uri.parse('http://localhost:${server.port}/mcp'));
    await expectLater(
      transport.fetchTaskState('missing'),
      throwsA(
        isA<McpTransportProtocolError>().having((e) => e.code, 'code', -32601),
      ),
    );
    await transport.close();
    await expectLater(
      transport.invokeTool(invocation),
      throwsA(isA<McpTransportClosed>()),
    );
  });
}
