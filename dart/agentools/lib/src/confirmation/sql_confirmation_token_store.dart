import '../contracts/confirmation_token_store.dart';
import '../internal/constant_time.dart';
import '../persistence/sql_dialect.dart';
import '../persistence/sql_executor.dart';
import 'confirmation_failure.dart';
import 'token_consume_admission.dart';
import 'token_consume_outcome.dart';
import 'token_envelope.dart';
import 'token_purpose.dart';

/// SQL-backed [ConfirmationTokenStore] supporting portable PostgreSQL,
/// PostgreSQL 19 `ON CONFLICT ... DO SELECT FOR UPDATE`, and SQLite STRICT.
///
/// Note on [supersede]: the 7-column `confirmation_consumed_tokens` schema
/// records token revocation (`outcome = 'policy_denied'`) without storing
/// `superseded_by_token_id`; the authoritative successor linkage is persisted
/// on the `ConfirmationRecord` / journal event (`superseded_by`).
final class SqlConfirmationTokenStore implements ConfirmationTokenStore {
  SqlConfirmationTokenStore(
    this._executor, {
    this.dialect,
    bool? usePg19OnConflictDoSelect,
  }) : usePg19OnConflictDoSelect =
           usePg19OnConflictDoSelect ?? (dialect == SqlDialect.postgres19Rls);

  final SqlExecutor _executor;

  /// Optional dialect selector (`sqliteStrict` vs `postgres19Rls`). When
  /// `null`, uses the portable PostgreSQL < 19 compatible path.
  final SqlDialect? dialect;

  /// Enables native PostgreSQL 19 `ON CONFLICT ... DO SELECT FOR UPDATE`
  /// when [dialect] is [SqlDialect.postgres19Rls].
  final bool usePg19OnConflictDoSelect;

  /// Underlying [TransactionalSqlExecutor] when the configured executor
  /// supports connection-pinned transactions, or `null` otherwise.
  TransactionalSqlExecutor? get transactionExecutor =>
      _executor is TransactionalSqlExecutor ? _executor : null;

  static const consumeSql = '''
INSERT INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  @tenant_id, @token_id, decode(@token_digest, 'hex'), @purpose, 'presented', @expires_at, @now
)
ON CONFLICT (tenant_id, token_id) DO NOTHING
RETURNING token_id
''';

  static const pg19ConsumeSql = '''
INSERT INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  @tenant_id, @token_id, decode(@token_digest, 'hex'), @purpose, 'presented', @expires_at, @now
)
ON CONFLICT (tenant_id, token_id) DO SELECT FOR UPDATE
RETURNING token_id, encode(token_digest, 'hex') AS token_digest, (xmax = 0) AS inserted
''';

  static const sqliteConsumeSql = '''
INSERT OR IGNORE INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  @tenant_id, @token_id, @token_digest, @purpose, 'presented', @expires_at, @now
)
''';

  static const selectDigestSql = '''
SELECT encode(token_digest, 'hex') AS token_digest
FROM confirmation_consumed_tokens
WHERE tenant_id = @tenant_id AND token_id = @token_id
''';

  static const sqliteSelectDigestSql = '''
SELECT token_digest
FROM confirmation_consumed_tokens
WHERE tenant_id = @tenant_id AND token_id = @token_id
''';

  static const refineSql = '''
UPDATE confirmation_consumed_tokens
SET outcome = @outcome
WHERE tenant_id = @tenant_id AND token_id = @token_id AND outcome = 'presented'
''';

  static const supersedeSql = '''
INSERT INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  @tenant_id, @token_id, decode(@token_digest, 'hex'), @purpose, 'policy_denied', @expires_at, @now
)
ON CONFLICT (tenant_id, token_id) DO NOTHING
RETURNING token_id
''';

  static const pg19SupersedeSql = '''
INSERT INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  @tenant_id, @token_id, decode(@token_digest, 'hex'), @purpose, 'policy_denied', @expires_at, @now
)
ON CONFLICT (tenant_id, token_id) DO SELECT FOR UPDATE
RETURNING token_id, encode(token_digest, 'hex') AS token_digest, (xmax = 0) AS inserted
''';

  static const sqliteSupersedeSql = '''
INSERT OR IGNORE INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  @tenant_id, @token_id, @token_digest, @purpose, 'policy_denied', @expires_at, @now
)
''';

  static const cleanupSql = '''
DELETE FROM confirmation_consumed_tokens
WHERE expires_at + make_interval(secs => @retention_seconds) < @now
''';

  static const sqliteCleanupSql = '''
DELETE FROM confirmation_consumed_tokens
WHERE julianday(expires_at) + (CAST(@retention_seconds AS REAL) / 86400.0) < julianday(@now)
''';

  @override
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) => _insertOrReject(
    tenantId: tenantId,
    tokenId: tokenId,
    tokenDigestHex: tokenDigestHex,
    purpose: purpose,
    expiresAt: expiresAt,
    now: now,
    ambientTx: ambientTx,
    portableSql: consumeSql,
    pg19Sql: pg19ConsumeSql,
    sqliteSql: sqliteConsumeSql,
  );

  @override
  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  }) async {
    final executor = ambientTx ?? _executor;
    await executor.execute(refineSql, {
      'tenant_id': tenantId,
      'token_id': tokenId,
      'outcome': outcome.wireValue,
    });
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
    if (supersededByTokenId.isEmpty || supersededByTokenId == tokenId) {
      throw ArgumentError.value(
        supersededByTokenId,
        'supersededByTokenId',
        'must be a distinct non-empty successor token id',
      );
    }
    await _insertOrReject(
      tenantId: tenantId,
      tokenId: tokenId,
      tokenDigestHex: tokenDigestHex,
      purpose: purpose,
      expiresAt: expiresAt,
      now: now,
      ambientTx: ambientTx,
      portableSql: supersedeSql,
      pg19Sql: pg19SupersedeSql,
      sqliteSql: sqliteSupersedeSql,
    );
  }

  Future<TokenConsumeAdmission> _insertOrReject({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    required SqlExecutor? ambientTx,
    required String portableSql,
    required String pg19Sql,
    required String sqliteSql,
  }) async {
    final executor = ambientTx ?? _executor;
    final params = <String, Object?>{
      'tenant_id': tenantId,
      'token_id': tokenId,
      'token_digest': tokenDigestHex,
      'purpose': purpose.wire,
      'expires_at': expiresAt.toUtc().toIso8601String(),
      'now': now.toUtc().toIso8601String(),
    };

    if (dialect == SqlDialect.postgres19Rls && usePg19OnConflictDoSelect) {
      final result = await executor.execute(pg19Sql, params);
      if (result.rows.isNotEmpty) {
        final row = result.rows.first;
        if (row['inserted'] == true) {
          return TokenConsumeAdmission.accepted;
        }
        _assertNoDigestCollision(row['token_digest'], tokenDigestHex);
      }
      throw ConfirmationFailure.spent();
    }

    if (dialect == SqlDialect.sqliteStrict) {
      return _runSqliteAtomic(ambientTx, (tx) async {
        final inserted = await tx.execute(sqliteSql, params);
        if (inserted.affectedRows > 0) {
          return TokenConsumeAdmission.accepted;
        }
        final existing = await tx.execute(sqliteSelectDigestSql, {
          'tenant_id': tenantId,
          'token_id': tokenId,
        });
        if (existing.rows.isNotEmpty) {
          _assertNoDigestCollision(
            existing.rows.first['token_digest'],
            tokenDigestHex,
          );
        }
        throw ConfirmationFailure.spent();
      });
    }

    final inserted = await executor.execute(portableSql, params);
    if (inserted.rows.isNotEmpty &&
        inserted.rows.first['token_id'] == tokenId) {
      return TokenConsumeAdmission.accepted;
    }
    final existing = await executor.execute(selectDigestSql, {
      'tenant_id': tenantId,
      'token_id': tokenId,
    });
    if (existing.rows.isNotEmpty) {
      _assertNoDigestCollision(
        existing.rows.first['token_digest'],
        tokenDigestHex,
      );
    }
    throw ConfirmationFailure.spent();
  }

  static void _assertNoDigestCollision(
    Object? rawDigest,
    String expectedDigestHex,
  ) {
    final digest = rawDigest?.toString().toLowerCase();
    if (digest != null &&
        !constantTimeStringEquals(digest, expectedDigestHex.toLowerCase())) {
      throw ConfirmationFailure.collision();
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
    final sql = dialect == SqlDialect.sqliteStrict
        ? sqliteCleanupSql
        : cleanupSql;
    final result = await _executor.execute(sql, {
      'retention_seconds': retention.inSeconds,
      'now': now.toUtc().toIso8601String(),
    });
    return result.affectedRows;
  }

  Future<T> _runSqliteAtomic<T>(
    SqlExecutor? ambientTx,
    Future<T> Function(SqlExecutor tx) body,
  ) async {
    if (ambientTx != null) {
      return body(ambientTx);
    }
    final executor = _executor;
    if (executor is! ImmediateTransactionalSqlExecutor) {
      throw StateError(
        'SqlDialect.sqliteStrict without ambientTx requires an '
        'ImmediateTransactionalSqlExecutor (BEGIN IMMEDIATE) to execute '
        'INSERT OR IGNORE and SELECT on one pinned write transaction.',
      );
    }
    return executor.immediateTransaction(body);
  }
}
