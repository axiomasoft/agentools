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

/// Optional capability for non-SQL token stores whose [supersede] mutation
/// cannot rely on SQL transaction rollback and must serialize per-token
/// operations and revert on downstream persistence failure.
abstract interface class ReversibleSupersedeTokenStore
    implements ConfirmationTokenStore {
  /// Serializes concurrent commit/supersede operations for `(tenantId, tokenId)`.
  Future<T> withTokenLock<T>({
    required String tenantId,
    required String tokenId,
    required Future<T> Function() action,
  });

  /// Reverts a [supersede] recorded for [supersededByTokenId] when persisting
  /// the successor proposal record fails.
  void revertSupersede({
    required String tenantId,
    required String tokenId,
    required String supersededByTokenId,
  });
}

/// Compatibility alias for callers migrating to [ConfirmationTokenStore].
typedef AmbientTxConfirmationTokenStore = ConfirmationTokenStore;
