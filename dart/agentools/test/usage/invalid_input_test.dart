import 'package:agentools/agentools.dart';
import 'package:test/test.dart';

import 'support/ledger_confirmation.dart';

void main() {
  test(
    'arguments that differ from the proposal throw ConfirmationFailure',
    () async {
      final bench = LedgerConfirmation()..approvals.granted = true;
      final token = await bench.prepare();

      await expectLater(
        bench.commit(token, arguments: const {'amount_minor': 1}),
        throwsA(
          isA<ConfirmationFailure>().having(
            (failure) => failure.error.code,
            'code',
            ConfirmationErrorCodes.argsMismatch,
          ),
        ),
      );
    },
  );
}
