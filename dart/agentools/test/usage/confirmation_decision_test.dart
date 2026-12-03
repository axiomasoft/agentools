import 'package:agentools/agentools.dart';
import 'package:test/test.dart';

import 'support/ledger_confirmation.dart';

void main() {
  test('confirmation is required, then accepted, then denied', () async {
    expect(
      GatePolicy().decide(ActionProfile(sideEffect: 'write')),
      PolicyVerdict.ask,
    );

    final bench = LedgerConfirmation();
    final blocked = await bench.prepare(actionId: 'action-required');
    await expectLater(
      bench.commit(blocked),
      throwsA(
        isA<ConfirmationFailure>().having(
          (failure) => failure.error.code,
          'code',
          ConfirmationErrorCodes.approvalMissing,
        ),
      ),
    );

    bench.approvals.granted = true;
    final accepted = await bench.commit(
      await bench.prepare(actionId: 'action-accepted'),
    );
    expect(accepted.actionId, 'action-accepted');
    expect(accepted.toolName, LedgerConfirmation.toolName);
    expect(accepted.principal, LedgerConfirmation.commitPrincipal);
    expect(accepted.value, isNotEmpty);

    bench.authorizer.allowed = false;
    await expectLater(
      bench.commit(await bench.prepare(actionId: 'action-denied')),
      throwsA(
        isA<ConfirmationFailure>().having(
          (failure) => failure.error.code,
          'code',
          ConfirmationErrorCodes.authorizationDenied,
        ),
      ),
    );
  });
}
