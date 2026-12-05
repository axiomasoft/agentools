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
    SqlExecutor? ambientTx,
  });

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

  Future<int> cleanup({required DateTime now, required Duration retention});
}

/// Compatibility alias for callers migrating to [ConfirmationTokenStore].
typedef AmbientTxConfirmationTokenStore = ConfirmationTokenStore;
