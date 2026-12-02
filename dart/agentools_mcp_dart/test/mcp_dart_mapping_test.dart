import 'package:agentools/agentools.dart';
import 'package:agentools_mcp_dart/src/mcp_dart_mapping.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';

void main() {
  test('complete result counts both content and structuredContent', () {
    final text = 'é' * 262144;
    final mapped = mapToolCallResult(
      CallToolResult.fromJson({
        'content': [
          {'type': 'text', 'text': text},
        ],
        'structuredContent': {'copy': text},
      }),
    );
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

    final mapped = mapToolCallResult(wire);

    expect(mapped.kind, McpToolOutcomeKind.inputRequired);
    expect(mapped.inputRequests, isNotEmpty);
    expect(mapped.requestState, isNull);
  });
}
