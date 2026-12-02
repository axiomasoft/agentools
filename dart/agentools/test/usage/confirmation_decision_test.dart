import 'package:agentools/agentools.dart';
import 'package:test/test.dart';

import 'support/ledger_confirmation.dart';

void main() {
  test('confirmation is required, then accepted, then denied', () {
    expect(
      GatePolicy().decide(ActionProfile(sideEffect: 'write')),
      PolicyVerdict.ask,
    );

    final bench = LedgerConfirmation();
    final blocked = bench.prepare(actionId: 'action-required');
    expect(
      () => bench.commit(blocked),
      throwsA(
        isA<ConfirmationFailure>().having(
          (failure) => failure.error.code,
          'code',
          ConfirmationErrorCodes.approvalMissing,
        ),
      ),
    );

    bench.approvals.granted = true;
    final accepted = bench.commit(bench.prepare(actionId: 'action-accepted'));
    expect(accepted.actionId, 'action-accepted');
    expect(accepted.toolName, LedgerConfirmation.toolName);
    expect(accepted.principal, LedgerConfirmation.commitPrincipal);
    expect(accepted.value, isNotEmpty);

    bench.authorizer.allowed = false;
    expect(
      () => bench.commit(bench.prepare(actionId: 'action-denied')),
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
