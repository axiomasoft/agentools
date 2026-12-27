import 'dart:convert';

import '../contracts/idempotency_store.dart';
import '../persistence/sql_dialect.dart';
import '../persistence/sql_executor.dart';
import '../tool/tool_execution_error.dart';
import 'deduplication_policy.dart';
import 'deduplication_state.dart';
import 'idempotency_acquisition.dart';
import 'idempotency_failure.dart';
import 'idempotency_lease.dart';
import 'idempotency_request.dart';
import 'lease_duration.dart';
import 'stored_result_digest.dart';
import 'stored_tool_result.dart';

export '../persistence/sql_dialect.dart';

final class SqlIdempotencyStore implements IdempotencyStore {
  SqlIdempotencyStore(
    this._executor,
    this._policy, {
    this.dialect,
    bool? usePg19OnConflictDoSelect,
  }) : usePg19OnConflictDoSelect =
           usePg19OnConflictDoSelect ?? (dialect == SqlDialect.postgres19Rls);

  final SqlExecutor _executor;
  final DeduplicationPolicy _policy;

  /// Optional dialect override. When `null`, uses the portable PostgreSQL < 19
  /// compatible `ON CONFLICT ... DO NOTHING` + `SELECT` path.
  final SqlDialect? dialect;

  /// Enables native PostgreSQL 19 `ON CONFLICT ... DO SELECT FOR UPDATE`
  /// upsert-locking when [dialect] is [SqlDialect.postgres19Rls]. Set to
  /// `false` on PG < 19 test environments to use the portable fallback.
  final bool usePg19OnConflictDoSelect;

  static const insertSql = '''
INSERT INTO agentools_idempotency_leases (
  tenant_id, tool_name, idempotency_key, fingerprint, state,
  lease_token, lease_until, attempt, result_json, result_digest, expires_at
) VALUES (
  @tenant_id, @tool_name, @idempotency_key, @fingerprint, 'in_progress',
  @lease_token, @lease_until, 1, NULL, NULL, @expires_at
)
ON CONFLICT (tenant_id, tool_name, idempotency_key) DO NOTHING
RETURNING tenant_id, attempt, lease_token, lease_until
''';

  static const pg19UpsertSelectSql = '''
INSERT INTO agentools_idempotency_leases (
  tenant_id, tool_name, idempotency_key, fingerprint, state,
  lease_token, lease_until, attempt, result_json, result_digest, expires_at
) VALUES (
  @tenant_id, @tool_name, @idempotency_key, @fingerprint, 'in_progress',
  @lease_token, @lease_until, 1, NULL, NULL, @expires_at
)
ON CONFLICT (tenant_id, tool_name, idempotency_key) DO SELECT FOR UPDATE
RETURNING tenant_id, fingerprint, state, lease_token, lease_until, attempt, result_json, result_digest, expires_at
''';

  static const sqliteInsertOrIgnoreSql = '''
INSERT OR IGNORE INTO agentools_idempotency_leases (
  tenant_id, tool_name, idempotency_key, fingerprint, state,
  lease_token, lease_until, attempt, result_json, result_digest, expires_at
) VALUES (
  @tenant_id, @tool_name, @idempotency_key, @fingerprint, 'in_progress',
  @lease_token, @lease_until, 1, NULL, NULL, @expires_at
)
''';

  static const selectSql = '''
SELECT fingerprint, state, lease_token, lease_until, attempt, result_json, result_digest, expires_at
FROM agentools_idempotency_leases
WHERE tenant_id = @tenant_id AND tool_name = @tool_name AND idempotency_key = @idempotency_key
''';

  static const takeoverSql = '''
UPDATE agentools_idempotency_leases
SET lease_token = @lease_token, attempt = attempt + 1, lease_until = @lease_until
WHERE tenant_id = @tenant_id AND tool_name = @tool_name AND idempotency_key = @idempotency_key
  AND fingerprint = @fingerprint AND state = 'in_progress' AND lease_until <= @now
RETURNING attempt, lease_token, lease_until
''';

  static const deleteCompletedSql = '''
DELETE FROM agentools_idempotency_leases
WHERE tenant_id = @tenant_id AND tool_name = @tool_name AND idempotency_key = @idempotency_key
  AND state = 'completed' AND expires_at <= @now
''';

  static const finishSql = '''
UPDATE agentools_idempotency_leases
SET state = 'completed', result_json = @result_json, result_digest = @result_digest,
    lease_token = NULL, lease_until = NULL
WHERE tenant_id = @tenant_id AND tool_name = @tool_name AND idempotency_key = @idempotency_key
  AND state = 'in_progress' AND lease_token = @lease_token
RETURNING tenant_id
''';

  static const finishFencedSql = '''
UPDATE agentools_idempotency_leases
SET state = 'completed', result_json = @result_json, result_digest = @result_digest,
    lease_token = NULL, lease_until = NULL
WHERE tenant_id = @tenant_id AND tool_name = @tool_name AND idempotency_key = @idempotency_key
  AND state = 'in_progress' AND lease_token = @lease_token AND lease_until > @now
RETURNING tenant_id
''';

  static const heartbeatSql = '''
UPDATE agentools_idempotency_leases
SET lease_until = @lease_until
WHERE tenant_id = @tenant_id AND tool_name = @tool_name AND idempotency_key = @idempotency_key
  AND state = 'in_progress' AND lease_token = @lease_token AND lease_until > @now
RETURNING lease_until
''';

  static const cleanupSql = '''
DELETE FROM agentools_idempotency_leases
WHERE state = 'completed' AND expires_at < @now
''';

  @override
  Future<IdempotencyAcquisition> acquire(
    IdempotencyRequest request,
    DateTime now,
    Duration leaseDuration, {
    SqlExecutor? ambientTx,
  }) async {
    final seconds = LeaseDuration.assertValid(leaseDuration);
    if (dialect == SqlDialect.sqliteStrict) {
      if (ambientTx != null) {
        return _acquireLoop(ambientTx, request, now, seconds);
      }
      final executor = _executor;
      if (executor is! ImmediateTransactionalSqlExecutor) {
        throw StateError(
          'SqlDialect.sqliteStrict without ambientTx requires an '
          'ImmediateTransactionalSqlExecutor (BEGIN IMMEDIATE) to execute '
          'INSERT OR IGNORE and SELECT on one pinned write transaction.',
        );
      }
      return executor.immediateTransaction(
        (session) => _acquireLoop(session, request, now, seconds),
      );
    }
    final executor = ambientTx ?? _executor;
    return _acquireLoop(executor, request, now, seconds);
  }

  Future<IdempotencyAcquisition> _acquireLoop(
    SqlExecutor executor,
    IdempotencyRequest request,
    DateTime now,
    int seconds,
  ) async {
    for (var i = 0; i < 3; i++) {
      final result = await _attemptAcquire(executor, request, now, seconds);
      if (result != null) {
        return result;
      }
    }
    throw StateError('Idempotency acquire could not converge.');
  }

  @override
  Future<IdempotencyLease> heartbeat(
    IdempotencyLease lease,
    DateTime now,
    Duration leaseDuration, {
    SqlExecutor? ambientTx,
  }) async {
    final seconds = LeaseDuration.assertValid(leaseDuration);
    final until = now.add(Duration(seconds: seconds));
    final executor = ambientTx ?? _executor;
    final result = await executor.execute(heartbeatSql, {
      ..._scope(lease.request),
      'lease_until': _formatTimestamp(until),
      'lease_token': lease.token,
      'now': _formatTimestamp(now),
    });
    if (result.rows.isEmpty) {
      throw IdempotencyFailure.lostLease();
    }
    return IdempotencyLease(
      request: lease.request,
      token: lease.token,
      attempt: lease.attempt,
      leaseUntil: until,
    );
  }

  @override
  Future<void> complete(
    IdempotencyLease lease,
    StoredToolResult result,
    StoredResultDigest digest,
    DateTime now, {
    SqlExecutor? ambientTx,
  }) async {
    await _finish(lease, result, digest, now, ambientTx: ambientTx);
  }

  @override
  Future<void> fail(
    IdempotencyLease lease,
    StoredToolResult result,
    StoredResultDigest digest,
    DateTime now, {
    SqlExecutor? ambientTx,
  }) async {
    await _finish(lease, result, digest, now, ambientTx: ambientTx);
  }

  @override
  Future<int> cleanup(DateTime now) async {
    return (await _executor.execute(cleanupSql, {
      'now': _formatTimestamp(now),
    })).affectedRows;
  }

  Future<IdempotencyAcquisition?> _attemptAcquire(
    SqlExecutor executor,
    IdempotencyRequest request,
    DateTime now,
    int seconds,
  ) async {
    final leaseUntil = now.add(Duration(seconds: seconds));
    final token = IdempotencyLease.issue(request, leaseUntil).token;
    final insertParams = {
      ..._scope(request),
      'fingerprint': request.argumentsFingerprint.value,
      'lease_token': token,
      'lease_until': _formatTimestamp(leaseUntil),
      'expires_at': _formatTimestamp(now.add(_policy.retention)),
    };

    if (dialect == SqlDialect.postgres19Rls && usePg19OnConflictDoSelect) {
      final upserted = await executor.execute(
        pg19UpsertSelectSql,
        insertParams,
      );
      if (upserted.rows.isEmpty) {
        return null;
      }
      final row = upserted.rows.first;
      if (row['state']?.toString() == 'in_progress' &&
          row['lease_token']?.toString() == token &&
          (row['attempt'] as num?)?.toInt() == 1) {
        return IdempotencyAcquisition(
          DeduplicationState.newIntent,
          lease: IdempotencyLease(
            request: request,
            token: token,
            attempt: 1,
            leaseUntil: leaseUntil,
          ),
        );
      }
      return _classifyExistingRow(executor, request, now, leaseUntil, row);
    }

    if (dialect == SqlDialect.sqliteStrict) {
      await executor.execute(sqliteInsertOrIgnoreSql, insertParams);
      final selected = await executor.execute(selectSql, _scope(request));
      if (selected.rows.isEmpty) {
        return null;
      }
      final row = selected.rows.first;
      if (row['state']?.toString() == 'in_progress' &&
          row['lease_token']?.toString() == token &&
          (row['attempt'] as num?)?.toInt() == 1) {
        return IdempotencyAcquisition(
          DeduplicationState.newIntent,
          lease: IdempotencyLease(
            request: request,
            token: token,
            attempt: 1,
            leaseUntil: leaseUntil,
          ),
        );
      }
      return _classifyExistingRow(executor, request, now, leaseUntil, row);
    }

    final inserted = await executor.execute(insertSql, insertParams);
    if (inserted.rows.isNotEmpty) {
      return IdempotencyAcquisition(
        DeduplicationState.newIntent,
        lease: IdempotencyLease(
          request: request,
          token: token,
          attempt: 1,
          leaseUntil: leaseUntil,
        ),
      );
    }
    final selected = await executor.execute(selectSql, _scope(request));
    if (selected.rows.isEmpty) {
      return null;
    }
    return _classifyExistingRow(
      executor,
      request,
      now,
      leaseUntil,
      selected.rows.first,
    );
  }

  Future<IdempotencyAcquisition?> _classifyExistingRow(
    SqlExecutor executor,
    IdempotencyRequest request,
    DateTime now,
    DateTime leaseUntil,
    Map<String, Object?> row,
  ) async {
    if (row['state']?.toString() == 'completed') {
      final expires = DateTime.parse(row['expires_at']!.toString());
      if (!expires.isAfter(now)) {
        await executor.execute(deleteCompletedSql, {
          ..._scope(request),
          'now': _formatTimestamp(now),
        });
        return null;
      }
      if (row['fingerprint']?.toString() !=
          request.argumentsFingerprint.value) {
        throw IdempotencyFailure.keyReuse(request.scope.key.value);
      }
      final decoded = _StoredToolResultCodec.decode(row);
      return IdempotencyAcquisition(
        DeduplicationState.duplicateCompleted,
        storedResult: decoded.result,
        storedResultDigest: decoded.digest,
      );
    }
    if (row['fingerprint']?.toString() != request.argumentsFingerprint.value) {
      throw IdempotencyFailure.keyReuse(request.scope.key.value);
    }
    final existingUntil = DateTime.parse(row['lease_until']!.toString());
    if (existingUntil.isAfter(now)) {
      final failure = IdempotencyFailure.inFlight(request.scope.key.value);
      return IdempotencyAcquisition(
        DeduplicationState.concurrentInFlight,
        error: failure.error,
      );
    }
    final previousToken = row['lease_token']?.toString();
    var takeoverToken = IdempotencyLease.issue(request, leaseUntil).token;
    while (takeoverToken == previousToken) {
      takeoverToken = IdempotencyLease.issue(request, leaseUntil).token;
    }
    final taken = await executor.execute(takeoverSql, {
      ..._scope(request),
      'fingerprint': request.argumentsFingerprint.value,
      'lease_token': takeoverToken,
      'lease_until': _formatTimestamp(leaseUntil),
      'now': _formatTimestamp(now),
    });
    if (taken.rows.isEmpty) {
      return null;
    }
    return IdempotencyAcquisition(
      DeduplicationState.newIntent,
      lease: IdempotencyLease(
        request: request,
        token: takeoverToken,
        attempt: (taken.rows.first['attempt'] as num).toInt(),
        leaseUntil: leaseUntil,
      ),
      takeover: true,
    );
  }

  Future<void> _finish(
    IdempotencyLease lease,
    StoredToolResult result,
    StoredResultDigest digest,
    DateTime now, {
    SqlExecutor? ambientTx,
  }) async {
    final executor = ambientTx ?? _executor;
    final updated = await executor.execute(finishFencedSql, {
      ..._scope(lease.request),
      'result_json': _StoredToolResultCodec.encode(result),
      'result_digest': digest.value,
      'lease_token': lease.token,
      'now': _formatTimestamp(now),
    });
    if (updated.rows.isEmpty) {
      throw IdempotencyFailure.lostLease();
    }
  }

  /// Formats timestamps with fixed 6-digit UTC microseconds for SQLite STRICT
  /// so lexicographic comparisons (`<=`, `>`) never invert 3- vs 6-digit
  /// fractional seconds (e.g. `.000Z` vs `.000123Z`).
  String _formatTimestamp(DateTime instant) {
    final utc = instant.toUtc();
    if (dialect != SqlDialect.sqliteStrict) {
      return utc.toIso8601String();
    }
    final year = utc.year.toString().padLeft(4, '0');
    final month = utc.month.toString().padLeft(2, '0');
    final day = utc.day.toString().padLeft(2, '0');
    final hour = utc.hour.toString().padLeft(2, '0');
    final minute = utc.minute.toString().padLeft(2, '0');
    final second = utc.second.toString().padLeft(2, '0');
    final micros = (utc.millisecond * 1000 + utc.microsecond)
        .toString()
        .padLeft(6, '0');
    return '$year-$month-${day}T$hour:$minute:$second.${micros}Z';
  }

  Map<String, Object?> _scope(IdempotencyRequest request) {
    return {
      'tenant_id': request.scope.tenantId,
      'tool_name': request.scope.toolName,
      'idempotency_key': request.scope.key.value,
    };
  }
}

final class _StoredToolResultCodec {
  static String encode(StoredToolResult result) {
    final payload = result.error != null
        ? {'error': result.error!.toMap()}
        : {'value': result.value};
    return jsonEncode(payload);
  }

  static ({StoredToolResult result, StoredResultDigest digest}) decode(
    Map<String, Object?> row,
  ) {
    final raw = row['result_json'];
    final Map<String, dynamic> payload;
    if (raw is String) {
      payload = jsonDecode(raw) as Map<String, dynamic>;
    } else if (raw is Map) {
      payload = Map<String, dynamic>.from(raw);
    } else {
      throw StateError('Stored result_json missing');
    }
    final digest = StoredResultDigest(row['result_digest']!.toString());
    final error = payload['error'];
    if (error is Map) {
      return (
        result: StoredToolResult(
          error: ToolExecutionError.fromMap(Map<String, dynamic>.from(error)),
        ),
        digest: digest,
      );
    }
    final value = payload['value'];
    return (
      result: StoredToolResult(
        value: value is Map
            ? Map<String, dynamic>.from(value)
            : <String, dynamic>{},
      ),
      digest: digest,
    );
  }
}
