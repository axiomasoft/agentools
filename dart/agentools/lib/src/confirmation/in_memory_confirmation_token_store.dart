import 'dart:async';

import '../contracts/confirmation_token_store.dart';
import '../internal/constant_time.dart';
import '../persistence/sql_executor.dart';
import 'confirmation_failure.dart';
import 'token_consume_admission.dart';
import 'token_consume_outcome.dart';
import 'token_envelope.dart';
import 'token_purpose.dart';

/// Testkit/reference only. Not a production constructor.
final class InMemoryConfirmationTokenStore
    implements ReversibleSupersedeTokenStore {
  final Map<String, _Row> _rows = {};
  final Map<String, Completer<void>> _locks = {};

  @override
  Future<T> withTokenLock<T>({
    required String tenantId,
    required String tokenId,
    required Future<T> Function() action,
  }) async {
    final key = '$tenantId\x00$tokenId';
    final previous = _locks[key];
    final current = Completer<void>();
    _locks[key] = current;

    if (previous != null) {
      await previous.future;
    }

    try {
      return await action();
    } finally {
      if (identical(_locks[key], current)) {
        _locks.remove(key);
      }
      current.complete();
    }
  }

  @override
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) async {
    _rejectAmbientTx(ambientTx);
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
    if (!constantTimeStringEquals(existing.digest, tokenDigestHex)) {
      throw ConfirmationFailure.collision();
    }
    throw ConfirmationFailure.spent();
  }

  @override
  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  }) async {
    _rejectAmbientTx(ambientTx);
    final key = '$tenantId${String.fromCharCode(0)}$tokenId';
    final row = _rows[key];
    if (row == null || row.outcome != null) {
      return;
    }
    _rows[key] = row.copyWith(outcome: outcome);
  }

  @override
  Future<void> supersede({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required String supersededByTokenId,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) async {
    _rejectAmbientTx(ambientTx);
    if (supersededByTokenId.isEmpty || supersededByTokenId == tokenId) {
      throw ArgumentError.value(
        supersededByTokenId,
        'supersededByTokenId',
        'must be a distinct non-empty successor token id',
      );
    }
    final key = '$tenantId${String.fromCharCode(0)}$tokenId';
    final existing = _rows[key];
    if (existing == null) {
      _rows[key] = _Row(
        digest: tokenDigestHex,
        purpose: purpose,
        outcome: TokenConsumeOutcome.policyDenied,
        expiresAt: expiresAt,
        presentedAt: now,
        supersededByTokenId: supersededByTokenId,
      );
      return;
    }
    if (!constantTimeStringEquals(existing.digest, tokenDigestHex)) {
      throw ConfirmationFailure.collision();
    }
    throw ConfirmationFailure.spent();
  }

  /// Reverts an in-memory [supersede] recorded for [supersededByTokenId] when
  /// a non-transactional caller fails to persist the updated proposal record.
  @override
  void revertSupersede({
    required String tenantId,
    required String tokenId,
    required String supersededByTokenId,
  }) {
    final key = '$tenantId${String.fromCharCode(0)}$tokenId';
    final existing = _rows[key];
    if (existing != null &&
        existing.supersededByTokenId == supersededByTokenId) {
      _rows.remove(key);
    }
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

  static void _rejectAmbientTx(SqlExecutor? ambientTx) {
    if (ambientTx != null) {
      throw StateError(
        'InMemoryConfirmationTokenStore cannot participate in a SQL ambientTx '
        'because in-memory token state does not roll back with SQL '
        'transactions.',
      );
    }
  }
}

final class _Row {
  const _Row({
    required this.digest,
    required this.purpose,
    required this.outcome,
    required this.expiresAt,
    required this.presentedAt,
    this.supersededByTokenId,
  });

  final String digest;
  final TokenPurpose purpose;

  /// `null` while the token is only presented.
  final TokenConsumeOutcome? outcome;
  final DateTime expiresAt;
  final DateTime presentedAt;
  final String? supersededByTokenId;

  _Row copyWith({
    required TokenConsumeOutcome outcome,
    String? supersededByTokenId,
  }) => _Row(
    digest: digest,
    purpose: purpose,
    outcome: outcome,
    expiresAt: expiresAt,
    presentedAt: presentedAt,
    supersededByTokenId: supersededByTokenId ?? this.supersededByTokenId,
  );
}
