import 'package:agentools/agentools.dart';
import 'package:test/test.dart';

void main() {
  test('a scenario calls a tool and returns its success', () async {
    final port = _PostingPort();

    final result = await ScenarioRunner().run(
      {
        'scenario_id': 'post-entry',
        'spec_rev': 'v1',
        'steps': [
          {
            'id': 'post',
            'tool': 'ledger_entry_post',
            'input_map': {'amount_minor': 100},
          },
        ],
      },
      const {},
      port,
    );

    expect(result.outcome, ScenarioOutcome.completed);
    expect(result.stoppedAtStepId, isNull);
    expect(result.stepResults['post'], {'posted': true, 'amount_minor': 100});
    expect(port.calls, hasLength(1));
    expect(port.calls.single.$1, 'ledger_entry_post');
    expect(port.calls.single.$2['amount_minor'], 100);
  });
}

final class _PostingPort implements ToolPort {
  final calls = <(String, Map<String, dynamic>)>[];

  @override
  Future<ToolExecutionResult> call(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    calls.add((tool, arguments));
    return ToolExecutionResult.success({
      'posted': true,
      'amount_minor': arguments['amount_minor'],
    });
  }
}
