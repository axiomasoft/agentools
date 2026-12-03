import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

import 'support/ledger_confirmation.dart';

void main() {
  test('the same idempotency key does not replay across tenants', () async {
    final store = InMemoryDeduplicationStore(
      DeduplicationPolicy(
        retention: const Duration(days: 1),
        confirmationLifetime: Duration.zero,
        clientRetryWindow: Duration.zero,
      ),
    );
    final port = _SharedPort();
    const key = 'at1:usage-tenant-1';
    const arguments = {'amount_minor': 100};

    final first = await _coordinator(
      store,
      port,
      'tenant-a',
    ).call('ledger_entry_post', arguments, key);
    final other = await _coordinator(
      store,
      port,
      'tenant-b',
    ).call('ledger_entry_post', arguments, key);
    final replay = await _coordinator(
      store,
      port,
      'tenant-a',
    ).call('ledger_entry_post', arguments, key);

    expect(first.value, {'receipt': 1});
    expect(other.value, {'receipt': 2});
    expect(replay.value, first.value);
    expect(port.calls, 2);
  });

  test('another tenant actor cannot commit a confirmation token', () async {
    final bench = LedgerConfirmation()..approvals.granted = true;
    final token = await bench.prepare();
    final owner = bench.actors.actor;
    bench.actors.actor = AuthenticatedActor(
      id: LedgerConfirmation.commitPrincipal,
      tenantId: 'tenant-b',
    );

    await expectLater(
      bench.commit(token),
      throwsA(
        isA<ConfirmationFailure>().having(
          (failure) => failure.error.code,
          'code',
          ConfirmationErrorCodes.contextMismatch,
        ),
      ),
    );

    bench.actors.actor = owner;
    final committed = await bench.commit(token);
    expect(committed.actionId, token.actionId);
    expect(committed.toolName, LedgerConfirmation.toolName);
  });

  test('another actor cannot commit a different principal', () async {
    final bench = LedgerConfirmation()..approvals.granted = true;
    final token = await bench.prepare();
    bench.actors.actor = AuthenticatedActor(
      id: 'intruder-1',
      tenantId: LedgerConfirmation.tenantId,
    );

    await expectLater(
      bench.commit(token),
      throwsA(
        isA<ConfirmationFailure>().having(
          (failure) => failure.error.code,
          'code',
          ConfirmationErrorCodes.principalMismatch,
        ),
      ),
    );
  });
}

IdempotencyCoordinator _coordinator(
  InMemoryDeduplicationStore store,
  ToolPort tools,
  String tenantId,
) {
  return IdempotencyCoordinator(
    store: store,
    catalog: ToolIdempotencyCatalog(
      const {'ledger_entry_post': ToolIdempotencyCapability.nativeKey},
      const {'ledger_entry_post': 'write'},
    ),
    tools: tools,
    canonicalizer: Canonicalizer(),
    tenantId: tenantId,
    actionId: 'action-1',
  );
}

final class _SharedPort implements ToolPort {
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
