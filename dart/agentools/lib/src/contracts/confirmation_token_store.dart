import '../confirmation/token_consume_admission.dart';
import '../confirmation/token_consume_outcome.dart';
import '../confirmation/token_purpose.dart';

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
