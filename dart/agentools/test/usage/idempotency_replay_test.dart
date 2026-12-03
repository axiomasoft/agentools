import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  test(
    'replaying the same idempotency key returns the stored success',
    () async {
      final port = _OncePort();
      final coordinator = _coordinator(port, 'tenant-a');
      const key = 'at1:usage-replay-01';
      const arguments = {'amount_minor': 100};

      final first = await coordinator.call('ledger_entry_post', arguments, key);
      final replay = await coordinator.call(
        'ledger_entry_post',
        arguments,
        key,
      );

      expect(first.isError, isFalse);
      expect(first.value, {'receipt': 1});
      expect(replay.value, first.value);
      expect(port.calls, 1);
    },
  );
}

IdempotencyCoordinator _coordinator(_OncePort port, String tenantId) {
  return IdempotencyCoordinator(
    store: InMemoryDeduplicationStore(
      DeduplicationPolicy(
        retention: const Duration(days: 1),
        confirmationLifetime: Duration.zero,
        clientRetryWindow: Duration.zero,
      ),
    ),
    catalog: ToolIdempotencyCatalog(
      const {'ledger_entry_post': ToolIdempotencyCapability.nativeKey},
      const {'ledger_entry_post': 'write'},
    ),
    tools: port,
    canonicalizer: Canonicalizer(),
    tenantId: tenantId,
    actionId: 'action-1',
  );
}

final class _OncePort implements ToolPort {
  var calls = 0;

  @override
  Future<ToolExecutionResult> call(
    String tool,
    Map<String, dynamic> arguments,
    String idempotencyKey,
  ) async {
    calls++;
    return ToolExecutionResult.success({'receipt': calls});
  }
}
