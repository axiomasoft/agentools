import 'package:agentools/agentools.dart';
import 'package:agentools_mcp_dart/src/mcp_dart_mapping.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';

void main() {
  test('complete result counts both content and structuredContent', () {
    final text = 'é' * 262144;
    final mapped =
        mapToolCallResult(
              CallToolResult.fromJson({
                'content': [
                  {'type': 'text', 'text': text},
                ],
                'structuredContent': {'copy': text},
              }),
            )
            as McpToolCompleted;
    expect(mapped.isError, isTrue);
    expect(
      mapped.structuredContent?['code'],
      'agentools.budget.limit_exceeded',
    );
    expect(mapped.structuredContent?['retryable'], isFalse);
  });

  test('input_required permits an omitted request state', () {
    final wire = InputRequiredResult.fromJson({
      'resultType': 'input_required',
      'inputRequests': {
        'confirm': {'method': 'roots/list', 'params': <String, dynamic>{}},
      },
    });

    final mapped = mapToolCallResult(wire) as McpToolInputRequired;

    expect(mapped.inputRequests, isNotEmpty);
    expect(mapped.requestState, isNull);
  });

  test('task statuses keep their wire meaning', () {
    expect(
      TaskStatus.values.map((status) => mapTaskStatus(status).wireValue),
      TaskStatus.values.map((status) => status.name),
    );
  });

  test('task result maps to a typed task outcome', () {
    final mapped = mapToolCallResult(
      CreateTaskExtensionResult.fromJson({
        'resultType': 'task',
        'taskId': 'task-7',
        'status': 'input_required',
        'createdAt': '2026-07-28T00:00:00Z',
        'lastUpdatedAt': '2026-07-28T00:00:00Z',
        'ttlMs': 60000,
      }),
    );

    expect(
      mapped,
      isA<McpToolTaskCreated>()
          .having((task) => task.taskId, 'taskId', 'task-7')
          .having(
            (task) => task.taskStatus,
            'taskStatus',
            RemoteTaskStatus.inputRequired,
          ),
    );
  });
}
