import '../confirmation/token_consume_admission.dart';
import '../confirmation/token_consume_outcome.dart';
import '../confirmation/token_purpose.dart';
import '../persistence/sql_executor.dart';

abstract interface class ConfirmationTokenStore {
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
  });

  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
  });

  Future<int> cleanup({required DateTime now, required Duration retention});
}

/// Extension of [ConfirmationTokenStore] supporting caller-owned ambient SQL
/// transactions (`ambientTx`) and atomic draft superseding without breaking
/// N-1 implementors of [ConfirmationTokenStore].
abstract interface class AmbientTxConfirmationTokenStore
    implements ConfirmationTokenStore {
  @override
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  });

  @override
  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  });

  Future<void> supersede({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required String supersededByTokenId,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  });
}
