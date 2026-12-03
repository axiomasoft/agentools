import '../contracts/confirmation_token_store.dart';
import 'confirmation_failure.dart';
import 'token_consume_admission.dart';
import 'token_consume_outcome.dart';
import 'token_envelope.dart';
import 'token_purpose.dart';

/// Testkit/reference only. Not a production constructor.
final class InMemoryConfirmationTokenStore implements ConfirmationTokenStore {
  final Map<String, _Row> _rows = {};

  @override
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
  }) async {
    final key = '$tenantId${String.fromCharCode(0)}$tokenId';
    final existing = _rows[key];
    if (existing == null) {
      _rows[key] = _Row(
        digest: tokenDigestHex,
        purpose: purpose,
        outcome: null,
        expiresAt: expiresAt,
        presentedAt: now,
      );
      return TokenConsumeAdmission.accepted;
    }
    if (existing.digest != tokenDigestHex) {
      throw ConfirmationFailure.collision();
    }
    throw ConfirmationFailure.spent();
  }

  @override
  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
  }) async {
    final key = '$tenantId${String.fromCharCode(0)}$tokenId';
    final row = _rows[key];
    if (row == null || row.outcome != null) {
      return;
    }
    _rows[key] = row.copyWith(outcome: outcome);
  }

  @override
  Future<int> cleanup({
    required DateTime now,
    required Duration retention,
  }) async {
    if (retention.inSeconds < TokenEnvelope.minRetentionSeconds) {
      throw ArgumentError(
        'Confirmation token retention must cover the maximum clock skew.',
      );
    }
    var removed = 0;
    for (final entry in _rows.entries.toList()) {
      if (entry.value.expiresAt.add(retention).isBefore(now)) {
        _rows.remove(entry.key);
        removed++;
      }
    }
    return removed;
  }
}

final class _Row {
  const _Row({
    required this.digest,
    required this.purpose,
    required this.outcome,
    required this.expiresAt,
    required this.presentedAt,
  });

  final String digest;
  final TokenPurpose purpose;

  /// `null` while the token is only presented.
  final TokenConsumeOutcome? outcome;
  final DateTime expiresAt;
  final DateTime presentedAt;

  _Row copyWith({required TokenConsumeOutcome outcome}) => _Row(
    digest: digest,
    purpose: purpose,
    outcome: outcome,
    expiresAt: expiresAt,
    presentedAt: presentedAt,
  );
}
