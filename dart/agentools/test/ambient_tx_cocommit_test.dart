import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

/// In-memory transactional SQL engine simulating ACID commit/rollback
/// semantics across confirmation tokens, confirmation records, idempotency
/// leases, event streams, and a business table. Also tracks SQLite
/// `BEGIN IMMEDIATE` / `COMMIT` / `ROLLBACK` transactions faithfully.
final class _InMemoryTransactionalDb
    implements ImmediateTransactionalSqlExecutor {
  final Map<String, Map<String, Object?>> _tokens = {};
  final Map<String, ConfirmationRecord> _records = {};
  final Map<String, Map<String, Object?>> _leases = {};
  final Map<String, int> _streams = {};
  final List<Map<String, Object?>> _events = [];
  final List<Map<String, Object?>> _businessRows = [];
  int _nextGlobalPosition = 0;

  _TxSession? _activeExplicitTx;
  Future<void> _txLock = Future<void>.value();
  int transactionCalls = 0;
  int immediateTransactionCalls = 0;
  final List<String> executedSql = [];

  Map<String, Map<String, Object?>> get tokens => _tokens;
  Map<String, ConfirmationRecord> get records => _records;
  Map<String, Map<String, Object?>> get leases => _leases;
  List<Map<String, Object?>> get events => _events;
  List<Map<String, Object?>> get businessRows => _businessRows;

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor session) body) =>
      _runSerializedTransaction(body, immediate: false);

  @override
  Future<T> immediateTransaction<T>(
    Future<T> Function(SqlExecutor session) body,
  ) => _runSerializedTransaction(body, immediate: true);

  Future<T> _runSerializedTransaction<T>(
    Future<T> Function(SqlExecutor session) body, {
    required bool immediate,
  }) {
    final completer = Completer<T>();
    final prev = _txLock;
    final next = Completer<void>();
    _txLock = next.future;
    unawaited(
      prev.then((_) async {
        if (immediate) {
          immediateTransactionCalls++;
        } else {
          transactionCalls++;
        }
        final tx = _TxSession(this);
        try {
          final result = await body(tx);
          tx._commit();
          completer.complete(result);
        } catch (error, stackTrace) {
          tx._rollback();
          completer.completeError(error, stackTrace);
        } finally {
          next.complete();
        }
      }),
    );
    return completer.future;
  }

  _TxSession beginManualTx() => _TxSession(this);

  @override
  Future<SqlQueryResult> execute(
    String sql,
    Map<String, Object?> params,
  ) async {
    final trimmed = sql.trim();
    if (trimmed == 'BEGIN IMMEDIATE') {
      executedSql.add(sql);
      if (_activeExplicitTx != null) {
        throw StateError('Cannot start a transaction within a transaction.');
      }
      _activeExplicitTx = _TxSession(this);
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }
    if (trimmed == 'COMMIT') {
      executedSql.add(sql);
      final tx = _activeExplicitTx;
      if (tx == null) {
        throw StateError('No active transaction to commit.');
      }
      _activeExplicitTx = null;
      tx._commit();
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }
    if (trimmed == 'ROLLBACK') {
      executedSql.add(sql);
      final tx = _activeExplicitTx;
      if (tx == null) {
        throw StateError('No active transaction to roll back.');
      }
      _activeExplicitTx = null;
      tx._rollback();
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }
    if (_activeExplicitTx != null) {
      return _activeExplicitTx!.execute(sql, params);
    }
    return _executeOnState(
      sql: sql,
      params: params,
      tokens: _tokens,
      records: _records,
      leases: _leases,
      streams: _streams,
      events: _events,
      businessRows: _businessRows,
      nextPosition: () => ++_nextGlobalPosition,
    );
  }

  SqlQueryResult _executeOnState({
    required String sql,
    required Map<String, Object?> params,
    required Map<String, Map<String, Object?>> tokens,
    required Map<String, ConfirmationRecord> records,
    required Map<String, Map<String, Object?>> leases,
    required Map<String, int> streams,
    required List<Map<String, Object?>> events,
    required List<Map<String, Object?>> businessRows,
    required int Function() nextPosition,
  }) {
    executedSql.add(sql);
    final trimmed = sql.trim();

    if (trimmed == 'BEGIN IMMEDIATE' ||
        trimmed == 'COMMIT' ||
        trimmed == 'ROLLBACK') {
      throw StateError('Nested transaction command inside ambientTx: $trimmed');
    }

    if (trimmed.startsWith('INSERT INTO business_ledger')) {
      businessRows.add(Map<String, Object?>.from(params));
      return SqlQueryResult(
        rows: [Map<String, Object?>.from(params)],
        affectedRows: 1,
      );
    }

    if (trimmed == 'UPSERT_CONFIRMATION_RECORD') {
      final record = params['record']! as ConfirmationRecord;
      final key =
          '${record.proposal.proposalId}:${record.proposal.proposalVersion}';
      records[key] = record;
      return const SqlQueryResult(rows: [], affectedRows: 1);
    }

    if (trimmed == 'SELECT_CONFIRMATION_RECORD') {
      final key = '${params['proposal_id']}:${params['proposal_version']}';
      final found = records[key];
      return found == null
          ? const SqlQueryResult(rows: [], affectedRows: 0)
          : SqlQueryResult(
              rows: [
                {'record': found},
              ],
              affectedRows: 1,
            );
    }

    if (sql == SqlConfirmationTokenStore.consumeSql ||
        sql == SqlConfirmationTokenStore.pg19ConsumeSql ||
        sql == SqlConfirmationTokenStore.sqliteConsumeSql) {
      final key = '${params['tenant_id']}\x00${params['token_id']}';
      final existing = tokens[key];
      if (existing == null) {
        final row = <String, Object?>{
          'tenant_id': params['tenant_id'],
          'token_id': params['token_id'],
          'token_digest': params['token_digest'],
          'purpose': params['purpose'],
          'outcome': 'presented',
          'expires_at': params['expires_at'],
          'presented_at': params['now'],
        };
        tokens[key] = row;
        if (sql == SqlConfirmationTokenStore.pg19ConsumeSql) {
          return SqlQueryResult(
            rows: [
              {
                'token_id': row['token_id'],
                'token_digest': row['token_digest'],
                'inserted': true,
              },
            ],
            affectedRows: 1,
          );
        }
        return SqlQueryResult(
          rows: [
            {'token_id': row['token_id']},
          ],
          affectedRows: 1,
        );
      }
      if (sql == SqlConfirmationTokenStore.pg19ConsumeSql) {
        return SqlQueryResult(
          rows: [
            {
              'token_id': existing['token_id'],
              'token_digest': existing['token_digest'],
              'inserted': false,
            },
          ],
          affectedRows: 0,
        );
      }
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }

    if (sql == SqlConfirmationTokenStore.selectDigestSql ||
        sql == SqlConfirmationTokenStore.sqliteSelectDigestSql) {
      final key = '${params['tenant_id']}\x00${params['token_id']}';
      final existing = tokens[key];
      return existing == null
          ? const SqlQueryResult(rows: [], affectedRows: 0)
          : SqlQueryResult(
              rows: [
                {'token_digest': existing['token_digest']},
              ],
              affectedRows: 1,
            );
    }

    if (sql == SqlConfirmationTokenStore.refineSql) {
      final key = '${params['tenant_id']}\x00${params['token_id']}';
      final existing = tokens[key];
      if (existing != null && existing['outcome'] == 'presented') {
        existing['outcome'] = params['outcome'];
        return const SqlQueryResult(rows: [], affectedRows: 1);
      }
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }

    if (sql == SqlConfirmationTokenStore.supersedeSql ||
        sql == SqlConfirmationTokenStore.pg19SupersedeSql ||
        sql == SqlConfirmationTokenStore.sqliteSupersedeSql) {
      final key = '${params['tenant_id']}\x00${params['token_id']}';
      final existing = tokens[key];
      if (existing == null) {
        final row = <String, Object?>{
          'tenant_id': params['tenant_id'],
          'token_id': params['token_id'],
          'token_digest': params['token_digest'],
          'purpose': params['purpose'],
          'outcome': 'policy_denied',
          'expires_at': params['expires_at'],
          'presented_at': params['now'],
        };
        tokens[key] = row;
        if (sql == SqlConfirmationTokenStore.pg19SupersedeSql) {
          return SqlQueryResult(
            rows: [
              {
                'token_id': row['token_id'],
                'token_digest': row['token_digest'],
                'inserted': true,
              },
            ],
            affectedRows: 1,
          );
        }
        return SqlQueryResult(
          rows: [
            {'token_id': params['token_id']},
          ],
          affectedRows: 1,
        );
      }
      if (sql == SqlConfirmationTokenStore.pg19SupersedeSql) {
        return SqlQueryResult(
          rows: [
            {
              'token_id': existing['token_id'],
              'token_digest': existing['token_digest'],
              'inserted': false,
            },
          ],
          affectedRows: 0,
        );
      }
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }

    if (sql == SqlConfirmationTokenStore.cleanupSql ||
        sql == SqlConfirmationTokenStore.sqliteCleanupSql) {
      final now = DateTime.parse(params['now']!.toString());
      final retention = Duration(seconds: params['retention_seconds']! as int);
      var removed = 0;
      for (final key in tokens.keys.toList()) {
        final expiresAt = DateTime.parse(tokens[key]!['expires_at']!.toString());
        if (expiresAt.add(retention).isBefore(now)) {
          tokens.remove(key);
          removed++;
        }
      }
      return SqlQueryResult(rows: const [], affectedRows: removed);
    }

    if (sql == SqlIdempotencyStore.insertSql ||
        sql == SqlIdempotencyStore.pg19UpsertSelectSql ||
        sql == SqlIdempotencyStore.sqliteInsertOrIgnoreSql) {
      final key =
          '${params['tenant_id']}\x00${params['tool_name']}\x00${params['idempotency_key']}';
      final existing = leases[key];
      if (existing == null) {
        final row = <String, Object?>{
          'tenant_id': params['tenant_id'],
          'tool_name': params['tool_name'],
          'idempotency_key': params['idempotency_key'],
          'fingerprint': params['fingerprint'],
          'state': 'in_progress',
          'lease_token': params['lease_token'],
          'lease_until': params['lease_until'],
          'attempt': 1,
          'result_json': null,
          'result_digest': null,
          'expires_at': params['expires_at'],
        };
        leases[key] = row;
        if (sql == SqlIdempotencyStore.sqliteInsertOrIgnoreSql) {
          return const SqlQueryResult(rows: [], affectedRows: 1);
        }
        return SqlQueryResult(
          rows: [Map<String, Object?>.from(row)],
          affectedRows: 1,
        );
      }
      if (sql == SqlIdempotencyStore.pg19UpsertSelectSql) {
        return SqlQueryResult(
          rows: [Map<String, Object?>.from(existing)],
          affectedRows: 0,
        );
      }
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }

    if (sql == SqlIdempotencyStore.selectSql) {
      final key =
          '${params['tenant_id']}\x00${params['tool_name']}\x00${params['idempotency_key']}';
      final existing = leases[key];
      return existing == null
          ? const SqlQueryResult(rows: [], affectedRows: 0)
          : SqlQueryResult(
              rows: [Map<String, Object?>.from(existing)],
              affectedRows: 1,
            );
    }

    if (sql == SqlIdempotencyStore.takeoverSql) {
      final key =
          '${params['tenant_id']}\x00${params['tool_name']}\x00${params['idempotency_key']}';
      final existing = leases[key];
      if (existing != null && existing['state'] == 'in_progress') {
        final until = DateTime.parse(existing['lease_until']!.toString());
        final now = DateTime.parse(params['now']!.toString());
        if (!until.isAfter(now)) {
          existing['lease_token'] = params['lease_token'];
          existing['attempt'] = (existing['attempt'] as int) + 1;
          existing['lease_until'] = params['lease_until'];
          return SqlQueryResult(
            rows: [
              {
                'attempt': existing['attempt'],
                'lease_token': existing['lease_token'],
                'lease_until': existing['lease_until'],
              },
            ],
            affectedRows: 1,
          );
        }
      }
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }

    if (sql == SqlIdempotencyStore.finishFencedSql ||
        sql == SqlIdempotencyStore.finishSql) {
      final key =
          '${params['tenant_id']}\x00${params['tool_name']}\x00${params['idempotency_key']}';
      final existing = leases[key];
      if (existing != null &&
          existing['state'] == 'in_progress' &&
          existing['lease_token'] == params['lease_token']) {
        if (sql == SqlIdempotencyStore.finishFencedSql) {
          final until = DateTime.parse(existing['lease_until']!.toString());
          final now = DateTime.parse(params['now']!.toString());
          if (!until.isAfter(now)) {
            return const SqlQueryResult(rows: [], affectedRows: 0);
          }
        }
        existing['state'] = 'completed';
        existing['result_json'] = params['result_json'];
        existing['result_digest'] = params['result_digest'];
        existing['lease_token'] = null;
        existing['lease_until'] = null;
        return SqlQueryResult(
          rows: [
            {'tenant_id': existing['tenant_id']},
          ],
          affectedRows: 1,
        );
      }
      return const SqlQueryResult(rows: [], affectedRows: 0);
    }

    if (sql == SqlEventStore.lockHeaderSql) {
      final key = '${params['tenant_id']}\x00${params['action_id']}';
      streams.putIfAbsent(key, () => 0);
      return const SqlQueryResult(rows: [], affectedRows: 1);
    }

    if (sql == SqlEventStore.selectHeaderSql) {
      final key = '${params['tenant_id']}\x00${params['action_id']}';
      final seq = streams[key] ?? 0;
      return SqlQueryResult(
        rows: [
          {'current_seq': seq},
        ],
        affectedRows: 1,
      );
    }

    if (sql == SqlEventStore.lookupSql) {
      final found = events
          .where(
            (row) =>
                row['tenant_id'] == params['tenant_id'] &&
                row['event_id'] == params['event_id'],
          )
          .toList();
      return SqlQueryResult(rows: found, affectedRows: found.length);
    }

    if (sql == SqlEventStore.tailHashSql) {
      final matching = events
          .where(
            (row) =>
                row['tenant_id'] == params['tenant_id'] &&
                row['action_id'] == params['action_id'],
          )
          .toList();
      if (matching.isEmpty) {
        return const SqlQueryResult(rows: [], affectedRows: 0);
      }
      matching.sort((a, b) => (b['seq'] as int).compareTo(a['seq'] as int));
      return SqlQueryResult(rows: [matching.first], affectedRows: 1);
    }

    if (sql == SqlEventStore.insertEventSql) {
      final position = nextPosition();
      final row = Map<String, Object?>.from(params)
        ..['global_position'] = position;
      events.add(row);
      return SqlQueryResult(
        rows: [
          {'seq': params['seq'], 'global_position': position},
        ],
        affectedRows: 1,
      );
    }

    if (sql == SqlEventStore.updateHeaderSql) {
      final key = '${params['tenant_id']}\x00${params['action_id']}';
      streams[key] = params['current_seq'] as int;
      return const SqlQueryResult(rows: [], affectedRows: 1);
    }

    if (sql == SqlEventStore.loadSql) {
      final afterSeq = params['after_seq'] as int;
      final limit = params['limit'] as int;
      final matching =
          events
              .where(
                (row) =>
                    row['tenant_id'] == params['tenant_id'] &&
                    row['action_id'] == params['action_id'] &&
                    (row['seq'] as int) > afterSeq,
              )
              .toList()
            ..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
      final page = matching.take(limit).toList();
      return SqlQueryResult(rows: page, affectedRows: page.length);
    }

    throw UnsupportedError('Unhandled SQL in test DB: $sql');
  }
}

final class _TxSession implements SqlExecutor {
  _TxSession(this._db)
    : _tokens = {
        for (final e in _db._tokens.entries)
          e.key: Map<String, Object?>.from(e.value),
      },
      _records = Map<String, ConfirmationRecord>.from(_db._records),
      _leases = {
        for (final e in _db._leases.entries)
          e.key: Map<String, Object?>.from(e.value),
      },
      _streams = Map<String, int>.from(_db._streams),
      _events = [
        for (final row in _db._events) Map<String, Object?>.from(row),
      ],
      _businessRows = [
        for (final row in _db._businessRows) Map<String, Object?>.from(row),
      ],
      _nextPosition = _db._nextGlobalPosition;

  final _InMemoryTransactionalDb _db;
  final Map<String, Map<String, Object?>> _tokens;
  final Map<String, ConfirmationRecord> _records;
  final Map<String, Map<String, Object?>> _leases;
  final Map<String, int> _streams;
  final List<Map<String, Object?>> _events;
  final List<Map<String, Object?>> _businessRows;
  int _nextPosition;
  bool _closed = false;

  @override
  Future<SqlQueryResult> execute(
    String sql,
    Map<String, Object?> params,
  ) async {
    if (_closed) {
      throw StateError('Transaction already closed.');
    }
    return _db._executeOnState(
      sql: sql,
      params: params,
      tokens: _tokens,
      records: _records,
      leases: _leases,
      streams: _streams,
      events: _events,
      businessRows: _businessRows,
      nextPosition: () => ++_nextPosition,
    );
  }

  void commit() => _commit();
  void rollback() => _rollback();

  void _commit() {
    if (_closed) return;
    _closed = true;
    _db._tokens
      ..clear()
      ..addAll(_tokens);
    _db._records
      ..clear()
      ..addAll(_records);
    _db._leases
      ..clear()
      ..addAll(_leases);
    _db._streams
      ..clear()
      ..addAll(_streams);
    _db._events
      ..clear()
      ..addAll(_events);
    _db._businessRows
      ..clear()
      ..addAll(_businessRows);
    _db._nextGlobalPosition = _nextPosition;
  }

  void _rollback() {
    _closed = true;
  }
}

final class _ForcedRollback implements Exception {}

DeduplicationPolicy _policy() => DeduplicationPolicy(
  retention: const Duration(days: 1),
  confirmationLifetime: Duration.zero,
  clientRetryWindow: Duration.zero,
);

IdempotencyRequest _idempotencyRequest({
  String key = 'at1:cocommit01',
  String jcs = '{"amount":1000}',
}) => IdempotencyRequest(
  scope: IdempotencyScope(
    tenantId: 'tenant-1',
    toolName: 'ledger_post_entry',
    key: IdempotencyKey(key),
  ),
  argumentsFingerprint: ArgumentsFingerprint.fromJcs(jcs),
  actionId: 'action-1',
);

UncommittedEvent _event(String eventId) => UncommittedEvent(
  eventId: eventId,
  kind: 'action_created',
  eventVersion: 1,
  specRevision: 'v1',
  actor: Actor(type: 'user', id: 'user-1'),
  timestamp: '2026-09-20T10:00:00+00:00',
  payload: const {'entry': 'JE-001'},
);

ConfirmationService _buildConfirmationService({
  required _InMemoryTransactionalDb db,
  required ConfirmationTokenStore tokenStore,
  required DateTime now,
  ConfirmationRecordStore? recordStore,
  TransactionalSqlExecutor? transactionExecutor,
}) {
  final keys = StaticTokenKeyProvider(
    SigningKey(
      id: KeyId('k-1'),
      algorithm: 'HS256',
      secret: utf8.encode('0123456789abcdef0123456789abcdef'),
    ),
  );
  final descriptor = ToolDescriptor.fromMap({
    'name': 'ledger_post_entry',
    'description':
        'Purpose: Post an accounting entry.\n'
        'Call when: Posting a balanced entry.\n'
        'Required arguments: amount_minor.\n'
        'Example: {"amount_minor":1000}',
    'inputSchema': {
      'type': 'object',
      'properties': {
        'amount_minor': {'type': 'integer'},
      },
      'required': ['amount_minor'],
      'additionalProperties': false,
    },
    'annotations': {
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': true,
      'openWorldHint': false,
    },
    '_meta': {
      'dev.agentools/action': {
        'side_effect': 'write',
        'confirmation': 'confirm',
        'idempotent_commit': true,
      },
    },
  });
  final effectiveRecords = recordStore ?? _SqlTestRecordStore(db);
  return ConfirmationService(
    protocol: ConfirmationProtocol(
      keys: keys,
      store: tokenStore,
      issuer: 'https://issuer.example',
      audience: 'https://audience.example',
    ),
    keys: keys,
    store: tokenStore,
    issuer: 'https://issuer.example',
    audience: 'https://audience.example',
    actors: _StaticActor(
      AuthenticatedActor(id: 'user-1', tenantId: 'tenant-1'),
    ),
    clock: FixedClock(now),
    descriptors: _StaticDescriptor(descriptor),
    contexts: _StaticContext(
      AuthorizationContext(
        tenantId: 'tenant-1',
        resourceId: 'doc-1',
        environmentAttributes: const {},
        riskAttributes: const {},
      ),
    ),
    policies: _StaticPolicy(
      ResolvedPolicy(
        policyId: 'pol-1',
        revision: '1',
        allowsCommit: true,
        commitPrincipal: 'user-1',
        confirmationTtlSeconds: 300,
        approvalRequirement: ApprovalRequirement.none(),
        validUntil: now.add(const Duration(hours: 2)),
      ),
    ),
    records: effectiveRecords,
    approvals: _NoApprovals(),
    authorizer: _AllowAll(),
    canonicalizer: Canonicalizer(),
    transactionExecutor: transactionExecutor,
  );
}

void main() {
  group('ambientTx L3 co-commit and rollback atomicity', () {
    test(
      'ROLLBACK of ambientTx reverts token consume, business row, event append, and idempotency complete atomically',
      () async {
        final db = _InMemoryTransactionalDb();
        // Public base contract ConfirmationTokenStore exposes ambientTx directly.
        final ConfirmationTokenStore tokenStore = SqlConfirmationTokenStore(
          db,
          dialect: SqlDialect.postgres19Rls,
        );
        final IdempotencyStore idempotencyStore = SqlIdempotencyStore(
          db,
          _policy(),
          dialect: SqlDialect.postgres19Rls,
        );
        final EventStore eventStore = SqlEventStore(db);

        final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
        final request = _idempotencyRequest();

        // TX1: acquire idempotency lease outside TX2
        final acquired = await idempotencyStore.acquire(
          request,
          now,
          const Duration(seconds: 60),
        );
        expect(acquired.state, DeduplicationState.newIntent);
        final lease = acquired.lease!;

        final txCallsBefore = db.transactionCalls;

        // TX2: consume token -> refineOutcome -> write business table -> append event -> complete lease -> ROLLBACK
        await expectLater(
          db.transaction((tx) async {
            final admission = await tokenStore.consume(
              tenantId: 'tenant-1',
              tokenId: 'tok-001',
              tokenDigestHex: 'a' * 64,
              purpose: TokenPurpose.confirmation,
              expiresAt: now.add(const Duration(minutes: 5)),
              now: now,
              ambientTx: tx,
            );
            expect(admission, TokenConsumeAdmission.accepted);

            await tokenStore.refineOutcome(
              tenantId: 'tenant-1',
              tokenId: 'tok-001',
              outcome: TokenConsumeOutcome.authorized,
              ambientTx: tx,
            );

            await tx.execute('INSERT INTO business_ledger VALUES (@id)', {
              'id': 'JE-001',
            });

            final appendResult = await eventStore.append(
              'tenant-1',
              'action-1',
              0,
              [_event('evt-001')],
              ambientTx: tx,
            );
            expect(appendResult.outcome, AppendResult.appended);

            await idempotencyStore.complete(
              lease,
              StoredToolResult(value: const {'posted': true}),
              StoredResultDigest.fromJcs('{"posted":true}'),
              now.add(const Duration(seconds: 5)),
              ambientTx: tx,
            );

            // Force rollback of the entire ambient transaction.
            throw _ForcedRollback();
          }),
          throwsA(isA<_ForcedRollback>()),
        );

        // SqlEventStore must NOT have opened a nested transaction.
        expect(db.transactionCalls, txCallsBefore + 1);

        // Verify full rollback across all 4 tables:
        expect(db.tokens, isEmpty);
        expect(db.businessRows, isEmpty);
        expect((await eventStore.load('tenant-1', 'action-1')).events, isEmpty);
        expect(
          db.leases.values.single['state'],
          'in_progress',
          reason: 'Lease must remain in_progress after TX2 rollback.',
        );
        expect(db.leases.values.single['lease_token'], lease.token);

        // Now run TX2 again and COMMIT: all 4 writes commit together.
        await db.transaction((tx) async {
          final admission = await tokenStore.consume(
            tenantId: 'tenant-1',
            tokenId: 'tok-001',
            tokenDigestHex: 'a' * 64,
            purpose: TokenPurpose.confirmation,
            expiresAt: now.add(const Duration(minutes: 5)),
            now: now,
            ambientTx: tx,
          );
          expect(admission, TokenConsumeAdmission.accepted);

          await tokenStore.refineOutcome(
            tenantId: 'tenant-1',
            tokenId: 'tok-001',
            outcome: TokenConsumeOutcome.authorized,
            ambientTx: tx,
          );

          await tx.execute('INSERT INTO business_ledger VALUES (@id)', {
            'id': 'JE-001',
          });

          await eventStore.append(
            'tenant-1',
            'action-1',
            0,
            [_event('evt-001')],
            ambientTx: tx,
          );

          await idempotencyStore.complete(
            lease,
            StoredToolResult(value: const {'posted': true}),
            StoredResultDigest.fromJcs('{"posted":true}'),
            now.add(const Duration(seconds: 5)),
            ambientTx: tx,
          );
        });

        expect(db.businessRows, hasLength(1));
        expect(
          (await eventStore.load('tenant-1', 'action-1')).events,
          hasLength(1),
        );
        expect(db.leases.values.single['state'], 'completed');

        // Replaying the committed token fails with spent.
        await expectLater(
          tokenStore.consume(
            tenantId: 'tenant-1',
            tokenId: 'tok-001',
            tokenDigestHex: 'a' * 64,
            purpose: TokenPurpose.confirmation,
            expiresAt: now.add(const Duration(minutes: 5)),
            now: now,
          ),
          throwsA(
            isA<ConfirmationFailure>().having(
              (f) => f.error.code,
              'code',
              ConfirmationErrorCodes.tokenSpent,
            ),
          ),
        );
      },
    );

    test(
      '16 concurrent consume() calls on the same token yield exactly 1 accepted and 15 TokenAlreadyConsumed',
      () async {
        final db = _InMemoryTransactionalDb();
        final tokenStore = SqlConfirmationTokenStore(
          db,
          dialect: SqlDialect.postgres19Rls,
        );
        final now = DateTime.utc(2026, 9, 20, 10, 0, 0);

        final results = await Future.wait(
          List.generate(16, (_) async {
            try {
              final admission = await tokenStore.consume(
                tenantId: 'tenant-race',
                tokenId: 'tok-race-16',
                tokenDigestHex: 'b' * 64,
                purpose: TokenPurpose.confirmation,
                expiresAt: now.add(const Duration(minutes: 5)),
                now: now,
              );
              return admission == TokenConsumeAdmission.accepted
                  ? 'accepted'
                  : 'other';
            } on ConfirmationFailure catch (failure) {
              return failure.error.code;
            }
          }),
        );

        expect(results.where((r) => r == 'accepted'), hasLength(1));
        expect(
          results.where((r) => r == ConfirmationErrorCodes.tokenSpent),
          hasLength(15),
        );
      },
    );

    test(
      'T14 PG19 ON CONFLICT DO SELECT FOR UPDATE and SQLite STRICT BEGIN IMMEDIATE/cleanup paths plus lease_token fencing',
      () async {
        final pgDb = _InMemoryTransactionalDb();
        final pgStore = SqlIdempotencyStore(
          pgDb,
          _policy(),
          dialect: SqlDialect.postgres19Rls,
        );
        final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
        final request = _idempotencyRequest(key: 'at1:t14pg1901');

        final first = await pgStore.acquire(
          request,
          now,
          const Duration(seconds: 30),
        );
        expect(first.state, DeduplicationState.newIntent);
        expect(pgDb.executedSql.last, SqlIdempotencyStore.pg19UpsertSelectSql);
        expect(
          SqlIdempotencyStore.pg19UpsertSelectSql,
          contains(
            'ON CONFLICT (tenant_id, tool_name, idempotency_key) DO SELECT FOR UPDATE',
          ),
        );

        // Stalled TX2 tries to finish after lease_until expired -> rejected!
        await expectLater(
          pgStore.complete(
            first.lease!,
            StoredToolResult(value: const {'late': true}),
            StoredResultDigest.fromJcs('{"late":true}'),
            now.add(const Duration(seconds: 31)),
          ),
          throwsA(
            isA<IdempotencyFailure>().having(
              (f) => f.error.code,
              'code',
              IdempotencyErrorCodes.lostLease,
            ),
          ),
        );

        // Takeover rotates lease_token and increments attempt.
        final afterExpiry = now.add(const Duration(seconds: 35));
        final taken = await pgStore.acquire(
          request,
          afterExpiry,
          const Duration(seconds: 30),
        );
        expect(taken.takeover, isTrue);
        expect(taken.lease!.attempt, 2);
        expect(taken.lease!.token, isNot(first.lease!.token));

        // Old lease_token cannot complete even if clock were earlier.
        await expectLater(
          pgStore.complete(
            first.lease!,
            StoredToolResult(value: const {'stale': true}),
            StoredResultDigest.fromJcs('{"stale":true}'),
            afterExpiry.add(const Duration(seconds: 1)),
          ),
          throwsA(
            isA<IdempotencyFailure>().having(
              (f) => f.error.code,
              'code',
              IdempotencyErrorCodes.lostLease,
            ),
          ),
        );

        // New rotated lease_token completes cleanly inside ambientTx.
        final tx = pgDb.beginManualTx();
        await pgStore.complete(
          taken.lease!,
          StoredToolResult(value: const {'ok': true}),
          StoredResultDigest.fromJcs('{"ok":true}'),
          afterExpiry.add(const Duration(seconds: 2)),
          ambientTx: tx,
        );
        tx.commit();
        expect(pgDb.leases.values.single['state'], 'completed');

        // SQLite STRICT without ambientTx uses ImmediateTransactionalSqlExecutor.immediateTransaction
        // (BEGIN IMMEDIATE) to pin INSERT OR IGNORE + SELECT to one write transaction.
        final sqliteDb = _InMemoryTransactionalDb();
        final sqliteStore = SqlIdempotencyStore(
          sqliteDb,
          _policy(),
          dialect: SqlDialect.sqliteStrict,
        );
        final sqliteAcq = await sqliteStore.acquire(
          _idempotencyRequest(key: 'at1:sqlite01'),
          now,
          const Duration(seconds: 30),
        );
        expect(sqliteAcq.state, DeduplicationState.newIntent);
        expect(sqliteDb.immediateTransactionCalls, 1);
        expect(sqliteDb.transactionCalls, 0);
        expect(sqliteDb.executedSql, [
          SqlIdempotencyStore.sqliteInsertOrIgnoreSql,
          SqlIdempotencyStore.selectSql,
        ]);

        // Concurrent SQLite STRICT acquire calls serialize cleanly through immediateTransaction.
        final concurrentAcqs = await Future.wait(
          List.generate(
            6,
            (i) => sqliteStore.acquire(
              _idempotencyRequest(key: 'at1:sqliteconc0$i'),
              now,
              const Duration(seconds: 30),
            ),
          ),
        );
        expect(
          concurrentAcqs.every((a) => a.state == DeduplicationState.newIntent),
          isTrue,
        );
        expect(sqliteDb.immediateTransactionCalls, 7);
        expect(sqliteDb.transactionCalls, 0);

        // SQLite STRICT rolls back its immediateTransaction when key reuse throws.
        sqliteDb.executedSql.clear();
        await expectLater(
          sqliteStore.acquire(
            _idempotencyRequest(key: 'at1:sqlite01', jcs: '{"amount":9999}'),
            now,
            const Duration(seconds: 30),
          ),
          throwsA(isA<IdempotencyFailure>()),
        );
        expect(sqliteDb.immediateTransactionCalls, 8);
        expect(sqliteDb.transactionCalls, 0);
        expect(sqliteDb.executedSql, [
          SqlIdempotencyStore.sqliteInsertOrIgnoreSql,
          SqlIdempotencyStore.selectSql,
        ]);

        // SQLite STRICT WITH ambientTx does NOT open a nested transaction.
        sqliteDb.executedSql.clear();
        final immBeforeAmbient = sqliteDb.immediateTransactionCalls;
        await sqliteDb.immediateTransaction((ambient) async {
          final acq2 = await sqliteStore.acquire(
            _idempotencyRequest(key: 'at1:sqlite02'),
            now,
            const Duration(seconds: 30),
            ambientTx: ambient,
          );
          expect(acq2.state, DeduplicationState.newIntent);
        });
        expect(sqliteDb.immediateTransactionCalls, immBeforeAmbient + 1);
        expect(sqliteDb.transactionCalls, 0);
        expect(sqliteDb.executedSql, [
          SqlIdempotencyStore.sqliteInsertOrIgnoreSql,
          SqlIdempotencyStore.selectSql,
        ]);

        // Plain non-transactional SqlExecutor AND deferred-only TransactionalSqlExecutor
        // with sqliteStrict and ambientTx == null fail closed (BEGIN IMMEDIATE required).
        for (final unsupportedExecutor in <SqlExecutor>[
          _NonTransactionalSqlExecutor(sqliteDb),
          _DeferredOnlyTransactionalExecutor(sqliteDb),
        ]) {
          final badIdemStore = SqlIdempotencyStore(
            unsupportedExecutor,
            _policy(),
            dialect: SqlDialect.sqliteStrict,
          );
          await expectLater(
            badIdemStore.acquire(
              _idempotencyRequest(key: 'at1:sqlitenontx'),
              now,
              const Duration(seconds: 30),
            ),
            throwsStateError,
          );
          final badTokenStore = SqlConfirmationTokenStore(
            unsupportedExecutor,
            dialect: SqlDialect.sqliteStrict,
          );
          await expectLater(
            badTokenStore.consume(
              tenantId: 'tenant-1',
              tokenId: 'tok-nontx',
              tokenDigestHex: 'd' * 64,
              purpose: TokenPurpose.confirmation,
              expiresAt: now.add(const Duration(minutes: 5)),
              now: now,
            ),
            throwsStateError,
          );
          await expectLater(
            badTokenStore.supersede(
              tenantId: 'tenant-1',
              tokenId: 'tok-nontx-sup',
              tokenDigestHex: 'e' * 64,
              purpose: TokenPurpose.confirmation,
              supersededByTokenId: 'tok-nontx-next',
              expiresAt: now.add(const Duration(minutes: 5)),
              now: now,
            ),
            throwsStateError,
          );
        }

        // SqlConfirmationTokenStore.consume & cleanup use immediateTransaction & SQLite SQL.
        final sqliteTokens = SqlConfirmationTokenStore(
          sqliteDb,
          dialect: SqlDialect.sqliteStrict,
        );
        final immBeforeConsume = sqliteDb.immediateTransactionCalls;
        await sqliteTokens.consume(
          tenantId: 'tenant-1',
          tokenId: 'tok-expired',
          tokenDigestHex: 'c' * 64,
          purpose: TokenPurpose.confirmation,
          expiresAt: now,
          now: now,
        );
        expect(sqliteDb.immediateTransactionCalls, immBeforeConsume + 1);
        expect(sqliteDb.transactionCalls, 0);
        sqliteDb.executedSql.clear();
        final deleted = await sqliteTokens.cleanup(
          now: now.add(const Duration(minutes: 10)),
          retention: const Duration(seconds: TokenEnvelope.minRetentionSeconds),
        );
        expect(deleted, 1);
        expect(sqliteDb.executedSql.single, SqlConfirmationTokenStore.sqliteCleanupSql);
        expect(SqlConfirmationTokenStore.sqliteCleanupSql, isNot(contains('make_interval')));
      },
    );

    test(
      'SQLite STRICT SQL statements execute cleanly on real sqlite3 engine',
      () async {
        final which = await Process.run('which', const ['sqlite3']);
        if (which.exitCode != 0) {
          return;
        }
        const script = '''
CREATE TABLE confirmation_consumed_tokens (
  tenant_id TEXT NOT NULL,
  token_id TEXT NOT NULL,
  token_digest TEXT NOT NULL,
  purpose TEXT NOT NULL,
  outcome TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  presented_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, token_id)
) STRICT;

CREATE TABLE agentools_idempotency_leases (
  tenant_id TEXT NOT NULL,
  tool_name TEXT NOT NULL,
  idempotency_key TEXT NOT NULL,
  fingerprint TEXT NOT NULL,
  state TEXT NOT NULL,
  lease_token TEXT,
  lease_until TEXT,
  attempt INTEGER NOT NULL,
  result_json TEXT,
  result_digest TEXT,
  expires_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, tool_name, idempotency_key)
) STRICT;

BEGIN IMMEDIATE;
INSERT OR IGNORE INTO confirmation_consumed_tokens (
  tenant_id, token_id, token_digest, purpose, outcome, expires_at, presented_at
) VALUES (
  't1', 'tok1', 'aaaa', 'confirmation', 'presented', '2026-09-20T10:00:00.000Z', '2026-09-20T09:55:00.000Z'
);
SELECT token_digest FROM confirmation_consumed_tokens WHERE tenant_id = 't1' AND token_id = 'tok1';
COMMIT;

DELETE FROM confirmation_consumed_tokens
WHERE julianday(expires_at) + (CAST(60 AS REAL) / 86400.0) < julianday('2026-09-20T10:05:00.000Z');
SELECT changes();

BEGIN IMMEDIATE;
INSERT OR IGNORE INTO agentools_idempotency_leases (
  tenant_id, tool_name, idempotency_key, fingerprint, state,
  lease_token, lease_until, attempt, result_json, result_digest, expires_at
) VALUES (
  't1', 'tool_a', 'at1:k1', 'sha-256:abc', 'in_progress',
  'lt-1', '2026-09-20T10:01:00.000Z', 1, NULL, NULL, '2026-09-21T10:00:00.000Z'
);
SELECT fingerprint, state, lease_token, lease_until, attempt, result_json, result_digest, expires_at
FROM agentools_idempotency_leases
WHERE tenant_id = 't1' AND tool_name = 'tool_a' AND idempotency_key = 'at1:k1';
COMMIT;
''';
        final result = await Process.run('sqlite3', ['-bail', ':memory:', script]);
        expect(result.exitCode, 0, reason: 'sqlite3 stderr: ${result.stderr}');
        final lines = (result.stdout as String).trim().split('\n');
        expect(lines, contains('aaaa'));
        expect(lines, contains('1'));
      },
    );

    test(
      'ConfirmationService.supersedeForEdit is atomic under ambientTx, transitions original to superseded (CNF-26), and rejects already-committed or concurrently-edited drafts',
      () async {
        final db = _InMemoryTransactionalDb();
        final tokenStore = SqlConfirmationTokenStore(
          db,
          dialect: SqlDialect.postgres19Rls,
        );
        final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
        final service = _buildConfirmationService(
          db: db,
          tokenStore: tokenStore,
          now: now,
        );

        final original = await service.prepare(
          actionId: 'act-edit',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 1000},
          preview: const {'summary': 'Original', 'changes': <Object?>[]},
        );

        // Rollback during supersedeForEdit reverts BOTH token supersede and record writes.
        await expectLater(
          db.transaction((tx) async {
            await service.supersedeForEdit(
              token: original.value,
              editedArguments: const {'amount_minor': 2500},
              editedPreview: const {'summary': 'RolledBack', 'changes': <Object?>[]},
              ambientTx: tx,
            );
            throw _ForcedRollback();
          }),
          throwsA(isA<_ForcedRollback>()),
        );
        expect(db.tokens, isEmpty);
        expect(db.records.length, 1);
        expect(
          db.records['${original.proposalId}:${original.proposalVersion}']
              ?.proposal
              .state,
          ProposalState.pending,
        );

        // Two concurrent supersedeForEdit calls on the same draft -> exactly 1 succeeds, 1 throws tokenSpent.
        final raceResults = await Future.wait(
          [2500, 3500].map((amount) async {
            try {
              final token = await db.transaction(
                (tx) => service.supersedeForEdit(
                  token: original.value,
                  editedArguments: {'amount_minor': amount},
                  editedPreview: {'summary': 'Edited $amount', 'changes': <Object?>[]},
                  ambientTx: tx,
                ),
              );
              return (token: token, code: null);
            } on ConfirmationFailure catch (failure) {
              return (token: null, code: failure.error.code);
            }
          }),
        );
        final winners = raceResults.where((r) => r.token != null).toList();
        final losers = raceResults.where((r) => r.code != null).toList();
        expect(winners, hasLength(1));
        expect(losers, hasLength(1));
        expect(losers.single.code, ConfirmationErrorCodes.tokenSpent);

        final edited = winners.single.token!;
        expect(edited.proposalVersion, 2);
        expect(edited.proposalId, isNot(original.proposalId));

        // Original proposal transitioned to ProposalState.superseded (CNF-26).
        final origRecord =
            db.records['${original.proposalId}:${original.proposalVersion}']!;
        expect(origRecord.proposal.state, ProposalState.superseded);
        expect(origRecord.proposal.supersededBy, edited.proposalId);

        // Old token cannot be committed after supersede.
        await expectLater(
          service.commit(
            token: original.value,
            arguments: const {'amount_minor': 1000},
          ),
          throwsA(
            isA<ConfirmationFailure>().having(
              (f) => f.error.code,
              'code',
              ConfirmationErrorCodes.tokenSpent,
            ),
          ),
        );

        // Commit edited token inside an ambientTx that rolls back -> token stays reusable.
        final winnerAmount =
            edited.argsFingerprint.value ==
                ArgumentsFingerprint.fromArguments(
                  const {'amount_minor': 2500},
                  Canonicalizer(),
                ).value
            ? 2500
            : 3500;
        await expectLater(
          db.transaction((tx) async {
            await service.commit(
              token: edited.value,
              arguments: {'amount_minor': winnerAmount},
              ambientTx: tx,
            );
            throw _ForcedRollback();
          }),
          throwsA(isA<_ForcedRollback>()),
        );

        // Commit edited token inside an ambientTx that commits -> succeeds!
        await db.transaction((tx) async {
          final committed = await service.commit(
            token: edited.value,
            arguments: {'amount_minor': winnerAmount},
            ambientTx: tx,
          );
          expect(committed.proposalVersion, 2);
        });
        expect(db.tokens['tenant-1\x00${edited.jti}']?['outcome'], 'authorized');

        // Calling supersedeForEdit on an already committed token MUST throw tokenSpent and NOT create v3!
        final recordCountBefore = db.records.length;
        await expectLater(
          db.transaction(
            (tx) => service.supersedeForEdit(
              token: edited.value,
              editedArguments: const {'amount_minor': 9999},
              editedPreview: const {'summary': 'IllegalEdit', 'changes': <Object?>[]},
              ambientTx: tx,
            ),
          ),
          throwsA(
            isA<ConfirmationFailure>().having(
              (f) => f.error.code,
              'code',
              ConfirmationErrorCodes.tokenSpent,
            ),
          ),
        );
        expect(db.records.length, recordCountBefore);
      },
    );

    test(
      'supersedeForEdit without ambientTx rolls back atomically on successor save failure so original token remains valid',
      () async {
        // 1. SQL-backed stores with ambientTx == null auto-wrap in TransactionalSqlExecutor.transaction.
        final db = _InMemoryTransactionalDb();
        final tokenStore = SqlConfirmationTokenStore(
          db,
          dialect: SqlDialect.postgres19Rls,
        );
        final recordStore = _SqlTestRecordStore(db);
        final now = DateTime.utc(2026, 9, 20, 10, 0, 0);
        final service = _buildConfirmationService(
          db: db,
          tokenStore: tokenStore,
          now: now,
          recordStore: recordStore,
        );

        final original = await service.prepare(
          actionId: 'act-no-ambient',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 1000},
          preview: const {'summary': 'Original', 'changes': <Object?>[]},
        );

        // Fail specifically when saving the successor (version 2) record.
        recordStore.failOnVersion = 2;
        await expectLater(
          service.supersedeForEdit(
            token: original.value,
            editedArguments: const {'amount_minor': 2500},
            editedPreview: const {'summary': 'Fails', 'changes': <Object?>[]},
          ),
          throwsA(isA<_ForcedRollback>()),
        );
        expect(db.tokens, isEmpty);
        expect(
          db.records['${original.proposalId}:${original.proposalVersion}']
              ?.proposal
              .state,
          ProposalState.pending,
        );
        expect(db.records.length, 1);

        // Retry with the original token now succeeds cleanly!
        recordStore.failOnVersion = null;
        final succeeded = await service.supersedeForEdit(
          token: original.value,
          editedArguments: const {'amount_minor': 2500},
          editedPreview: const {'summary': 'RetryOK', 'changes': <Object?>[]},
        );
        expect(succeeded.proposalVersion, 2);
        expect(
          db.records['${original.proposalId}:${original.proposalVersion}']
              ?.proposal
              .state,
          ProposalState.superseded,
        );

        // 2. Non-transactional SQL executor without ambientTx fails closed before burning token.
        final nonTxTokenStore = SqlConfirmationTokenStore(
          _NonTransactionalSqlExecutor(db),
          dialect: SqlDialect.postgres19Rls,
        );
        final nonTxService = _buildConfirmationService(
          db: db,
          tokenStore: nonTxTokenStore,
          now: now,
          recordStore: recordStore,
        );
        final orig2 = await nonTxService.prepare(
          actionId: 'act-nontx',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 500},
          preview: const {'summary': 'NonTx', 'changes': <Object?>[]},
        );
        await expectLater(
          nonTxService.supersedeForEdit(
            token: orig2.value,
            editedArguments: const {'amount_minor': 600},
            editedPreview: const {'summary': 'Edit', 'changes': <Object?>[]},
          ),
          throwsStateError,
        );
        expect(db.tokens.containsKey('tenant-1\x00${orig2.jti}'), isFalse);

        // 2b. SQLite STRICT supersedeForEdit without ambientTx requires ImmediateTransactionalSqlExecutor.
        final sqliteSupDb = _InMemoryTransactionalDb();
        final sqliteSupRecords = _SqlTestRecordStore(sqliteSupDb);
        final deferredSqliteService = _buildConfirmationService(
          db: sqliteSupDb,
          tokenStore: SqlConfirmationTokenStore(
            _DeferredOnlyTransactionalExecutor(sqliteSupDb),
            dialect: SqlDialect.sqliteStrict,
          ),
          now: now,
          recordStore: sqliteSupRecords,
        );
        final sqliteDraft = await deferredSqliteService.prepare(
          actionId: 'act-sqlite-sup',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 700},
          preview: const {'summary': 'SqliteDraft', 'changes': <Object?>[]},
        );
        await expectLater(
          deferredSqliteService.supersedeForEdit(
            token: sqliteDraft.value,
            editedArguments: const {'amount_minor': 800},
            editedPreview: const {'summary': 'Edit', 'changes': <Object?>[]},
          ),
          throwsStateError,
        );
        expect(sqliteSupDb.tokens, isEmpty);

        final immediateSqliteService = _buildConfirmationService(
          db: sqliteSupDb,
          tokenStore: SqlConfirmationTokenStore(
            sqliteSupDb,
            dialect: SqlDialect.sqliteStrict,
          ),
          now: now,
          recordStore: sqliteSupRecords,
        );
        final sqliteEdited = await immediateSqliteService.supersedeForEdit(
          token: sqliteDraft.value,
          editedArguments: const {'amount_minor': 800},
          editedPreview: const {'summary': 'EditOK', 'changes': <Object?>[]},
        );
        expect(sqliteEdited.proposalVersion, 2);
        expect(sqliteSupDb.immediateTransactionCalls, 1);
        expect(sqliteSupDb.transactionCalls, 0);

        // 3. Atomic in-memory stores without ambientTx leave zero orphaned successors
        // on failure OR concurrent edit races, and plain non-atomic stores fail closed.
        final memTokens = InMemoryConfirmationTokenStore();
        final memRecords = _FailingInMemoryRecordStore();
        final memService = _buildConfirmationService(
          db: db,
          tokenStore: memTokens,
          now: now,
          recordStore: memRecords,
        );
        final memOrig = await memService.prepare(
          actionId: 'act-mem',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 100},
          preview: const {'summary': 'Mem', 'changes': <Object?>[]},
        );
        expect(memRecords.records.length, 1);

        // Fail on successor save (version 2) -> zero orphaned successor, original stays pending.
        memRecords.failPredicate = (r) => r.proposal.proposalVersion == 2;
        await expectLater(
          memService.supersedeForEdit(
            token: memOrig.value,
            editedArguments: const {'amount_minor': 200},
            editedPreview: const {'summary': 'FailV2', 'changes': <Object?>[]},
          ),
          throwsA(isA<_ForcedRollback>()),
        );
        expect(memRecords.records.length, 1);
        expect(
          (await memRecords.record(
            memOrig.proposalId,
            memOrig.proposalVersion,
          ))?.proposal.state,
          ProposalState.pending,
        );

        // Fail on superseded original save (version 1) -> zero orphaned successor, original stays pending.
        memRecords.failPredicate = (r) =>
            r.proposal.proposalVersion == 1 &&
            r.proposal.state == ProposalState.superseded;
        await expectLater(
          memService.supersedeForEdit(
            token: memOrig.value,
            editedArguments: const {'amount_minor': 200},
            editedPreview: const {'summary': 'FailV1', 'changes': <Object?>[]},
          ),
          throwsA(isA<_ForcedRollback>()),
        );
        expect(memRecords.records.length, 1);
        expect(
          (await memRecords.record(
            memOrig.proposalId,
            memOrig.proposalVersion,
          ))?.proposal.state,
          ProposalState.pending,
        );

        // Two concurrent in-memory supersedeForEdit calls -> 1 succeeds, 1 throws tokenSpent,
        // and ZERO orphaned successor record is left by the loser.
        memRecords.failPredicate = null;
        final memRace = await Future.wait(
          [200, 300].map((amount) async {
            try {
              final next = await memService.supersedeForEdit(
                token: memOrig.value,
                editedArguments: {'amount_minor': amount},
                editedPreview: {
                  'summary': 'Race $amount',
                  'changes': <Object?>[],
                },
              );
              return (token: next, code: null);
            } on ConfirmationFailure catch (failure) {
              return (token: null, code: failure.error.code);
            }
          }),
        );
        final memWinners = memRace.where((r) => r.token != null).toList();
        final memLosers = memRace.where((r) => r.code != null).toList();
        expect(memWinners, hasLength(1));
        expect(memLosers, hasLength(1));
        expect(memLosers.single.code, ConfirmationErrorCodes.tokenSpent);
        expect(memRecords.records.length, 2);
        expect(
          (await memRecords.record(
            memOrig.proposalId,
            memOrig.proposalVersion,
          ))?.proposal.supersededBy,
          memWinners.single.token!.proposalId,
        );

        // Plain non-atomic ConfirmationRecordStore with InMemoryConfirmationTokenStore fails closed.
        final plainTokens = InMemoryConfirmationTokenStore();
        final plainRecords = _PlainInMemoryRecordStore();
        final plainService = _buildConfirmationService(
          db: db,
          tokenStore: plainTokens,
          now: now,
          recordStore: plainRecords,
        );
        final plainOrig = await plainService.prepare(
          actionId: 'act-plain',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 100},
          preview: const {'summary': 'Plain', 'changes': <Object?>[]},
        );
        await expectLater(
          plainService.supersedeForEdit(
            token: plainOrig.value,
            editedArguments: const {'amount_minor': 150},
            editedPreview: const {'summary': 'PlainEdit', 'changes': <Object?>[]},
          ),
          throwsStateError,
        );
        // Token was NOT burned before failing closed; committing the original token still works.
        await plainService.commit(
          token: plainOrig.value,
          arguments: const {'amount_minor': 100},
        );

        // 4. Incompatible mix: InMemoryConfirmationTokenStore + SQL transactional records
        // with ambientTx or transactionExecutor fails closed BEFORE burning token.
        final mixedDb = _InMemoryTransactionalDb();
        final mixedRecords = _SqlTestRecordStore(mixedDb);
        final mixedTokens = InMemoryConfirmationTokenStore();
        final mixedService = _buildConfirmationService(
          db: mixedDb,
          tokenStore: mixedTokens,
          now: now,
          recordStore: mixedRecords,
          transactionExecutor: mixedDb,
        );
        final mixedOrig = await mixedService.prepare(
          actionId: 'act-mixed',
          toolName: 'ledger_post_entry',
          arguments: const {'amount_minor': 400},
          preview: const {'summary': 'Mixed', 'changes': <Object?>[]},
        );

        // With ambientTx: rejected before touching in-memory token store.
        await expectLater(
          mixedDb.transaction(
            (tx) => mixedService.supersedeForEdit(
              token: mixedOrig.value,
              editedArguments: const {'amount_minor': 450},
              editedPreview: const {'summary': 'BadTx', 'changes': <Object?>[]},
              ambientTx: tx,
            ),
          ),
          throwsStateError,
        );
        expect(
          mixedDb.records['${mixedOrig.proposalId}:${mixedOrig.proposalVersion}']
              ?.proposal
              .state,
          ProposalState.pending,
        );

        // Without ambientTx but with transactionExecutor: also rejected before opening tx or burning token.
        final txCallsBeforeMixed = mixedDb.transactionCalls;
        await expectLater(
          mixedService.supersedeForEdit(
            token: mixedOrig.value,
            editedArguments: const {'amount_minor': 450},
            editedPreview: const {'summary': 'BadRunner', 'changes': <Object?>[]},
          ),
          throwsStateError,
        );
        expect(mixedDb.transactionCalls, txCallsBeforeMixed);

        // Direct InMemoryConfirmationTokenStore calls with non-null ambientTx fail closed before mutating _rows.
        final manualTx = mixedDb.beginManualTx();
        await expectLater(
          mixedTokens.consume(
            tenantId: 'tenant-1',
            tokenId: mixedOrig.jti,
            tokenDigestHex: 'a' * 64,
            purpose: TokenPurpose.confirmation,
            expiresAt: now.add(const Duration(minutes: 5)),
            now: now,
            ambientTx: manualTx,
          ),
          throwsStateError,
        );
        await expectLater(
          mixedTokens.supersede(
            tenantId: 'tenant-1',
            tokenId: mixedOrig.jti,
            tokenDigestHex: 'a' * 64,
            purpose: TokenPurpose.confirmation,
            supersededByTokenId: 'tok-other',
            expiresAt: now.add(const Duration(minutes: 5)),
            now: now,
            ambientTx: manualTx,
          ),
          throwsStateError,
        );
        await expectLater(
          mixedTokens.refineOutcome(
            tenantId: 'tenant-1',
            tokenId: mixedOrig.jti,
            outcome: TokenConsumeOutcome.authorized,
            ambientTx: manualTx,
          ),
          throwsStateError,
        );
        manualTx.rollback();

        // Wrapped InMemoryConfirmationTokenStore with ambientTx / transactionExecutor also fails closed before mutating _rows.
        final wrappedService = _buildConfirmationService(
          db: mixedDb,
          tokenStore: _DelegatingTokenStore(mixedTokens),
          now: now,
          recordStore: mixedRecords,
          transactionExecutor: mixedDb,
        );
        await expectLater(
          wrappedService.supersedeForEdit(
            token: mixedOrig.value,
            editedArguments: const {'amount_minor': 475},
            editedPreview: const {'summary': 'Wrapped', 'changes': <Object?>[]},
          ),
          throwsStateError,
        );

        // Token was NEVER burned by any of the rejected calls above -> commit without ambientTx still succeeds!
        await mixedService.commit(
          token: mixedOrig.value,
          arguments: const {'amount_minor': 400},
        );
      },
    );

    test(
      'in-memory supersedeForEdit serializes concurrent callers per token so a second edit or commit waits for rollback instead of receiving a false tokenSpent',
      () async {
        final db = _InMemoryTransactionalDb();
        final now = DateTime.utc(2026, 9, 20, 10, 0, 0);

        // Case 1: First edit fails during saveSupersede and rolls back ->
        // second concurrent edit waits and succeeds cleanly without false tokenSpent.
        {
          final tokens = InMemoryConfirmationTokenStore();
          final records = _FailingInMemoryRecordStore();
          final service = _buildConfirmationService(
            db: db,
            tokenStore: tokens,
            now: now,
            recordStore: records,
          );
          final orig = await service.prepare(
            actionId: 'act-mem-conc-rollback',
            toolName: 'ledger_post_entry',
            arguments: const {'amount_minor': 100},
            preview: const {'summary': 'Orig', 'changes': <Object?>[]},
          );

          final firstSaveStarted = Completer<void>();
          final releaseFirstSave = Completer<void>();
          var saveSupersedeCalls = 0;
          records.onSaveSupersede = (supersededOriginal, successor) async {
            saveSupersedeCalls++;
            if (saveSupersedeCalls == 1) {
              firstSaveStarted.complete();
              await releaseFirstSave.future;
              throw _ForcedRollback();
            }
          };

          final edit1Future = service.supersedeForEdit(
            token: orig.value,
            editedArguments: const {'amount_minor': 200},
            editedPreview: const {'summary': 'Edit1', 'changes': <Object?>[]},
          );
          final edit1Expectation = expectLater(
            edit1Future,
            throwsA(isA<_ForcedRollback>()),
          );

          // Wait until edit1 has marked the token superseded and suspended in saveSupersede.
          await firstSaveStarted.future;

          var edit2Completed = false;
          final edit2Future = service
              .supersedeForEdit(
                token: orig.value,
                editedArguments: const {'amount_minor': 300},
                editedPreview: const {
                  'summary': 'Edit2',
                  'changes': <Object?>[],
                },
              )
              .whenComplete(() {
                edit2Completed = true;
              });

          // Pump the event loop: edit2 must still be waiting on edit1, not rejected with tokenSpent.
          await pumpEventQueue();
          expect(edit2Completed, isFalse);
          expect(saveSupersedeCalls, 1);

          // Roll back edit1 -> edit2 must now proceed and succeed.
          releaseFirstSave.complete();
          await edit1Expectation;
          final successor2 = await edit2Future;

          expect(saveSupersedeCalls, 2);
          expect(successor2.proposalVersion, 2);
          expect(
            successor2.argsFingerprint.value,
            ArgumentsFingerprint.fromArguments(
              const {'amount_minor': 300},
              Canonicalizer(),
            ).value,
          );
          expect(records.records.length, 2);
          final origRecord = await records.record(
            orig.proposalId,
            orig.proposalVersion,
          );
          expect(origRecord?.proposal.state, ProposalState.superseded);
          expect(origRecord?.proposal.supersededBy, successor2.proposalId);

          // Successor token from edit2 commits cleanly.
          await service.commit(
            token: successor2.value,
            arguments: const {'amount_minor': 300},
          );
        }

        // Case 2: First edit succeeds during saveSupersede ->
        // second concurrent edit waits for completion and then fails with tokenSpent.
        {
          final tokens = InMemoryConfirmationTokenStore();
          final records = _FailingInMemoryRecordStore();
          final service = _buildConfirmationService(
            db: db,
            tokenStore: tokens,
            now: now,
            recordStore: records,
          );
          final orig = await service.prepare(
            actionId: 'act-mem-conc-success',
            toolName: 'ledger_post_entry',
            arguments: const {'amount_minor': 100},
            preview: const {'summary': 'Orig', 'changes': <Object?>[]},
          );

          final firstSaveStarted = Completer<void>();
          final releaseFirstSave = Completer<void>();
          var saveSupersedeCalls = 0;
          records.onSaveSupersede = (supersededOriginal, successor) async {
            saveSupersedeCalls++;
            if (saveSupersedeCalls == 1) {
              firstSaveStarted.complete();
              await releaseFirstSave.future;
            }
          };

          final edit1Future = service.supersedeForEdit(
            token: orig.value,
            editedArguments: const {'amount_minor': 250},
            editedPreview: const {'summary': 'Edit1', 'changes': <Object?>[]},
          );

          await firstSaveStarted.future;

          var edit2Completed = false;
          final edit2Future = service
              .supersedeForEdit(
                token: orig.value,
                editedArguments: const {'amount_minor': 350},
                editedPreview: const {
                  'summary': 'Edit2',
                  'changes': <Object?>[],
                },
              )
              .whenComplete(() {
                edit2Completed = true;
              });
          final edit2Expectation = expectLater(
            edit2Future,
            throwsA(
              isA<ConfirmationFailure>().having(
                (f) => f.error.code,
                'code',
                ConfirmationErrorCodes.tokenSpent,
              ),
            ),
          );

          await pumpEventQueue();
          expect(edit2Completed, isFalse);

          releaseFirstSave.complete();
          final successor1 = await edit1Future;
          await edit2Expectation;

          expect(saveSupersedeCalls, 1);
          expect(records.records.length, 2);
          expect(
            (await records.record(
              orig.proposalId,
              orig.proposalVersion,
            ))?.proposal.supersededBy,
            successor1.proposalId,
          );
        }

        // Case 3: Concurrent commit waits for an in-flight in-memory edit that rolls back
        // and then commits the original token cleanly.
        {
          final tokens = InMemoryConfirmationTokenStore();
          final records = _FailingInMemoryRecordStore();
          final service = _buildConfirmationService(
            db: db,
            tokenStore: tokens,
            now: now,
            recordStore: records,
          );
          final orig = await service.prepare(
            actionId: 'act-mem-conc-commit-rollback',
            toolName: 'ledger_post_entry',
            arguments: const {'amount_minor': 100},
            preview: const {'summary': 'Orig', 'changes': <Object?>[]},
          );

          final firstSaveStarted = Completer<void>();
          final releaseFirstSave = Completer<void>();
          records.onSaveSupersede = (supersededOriginal, successor) async {
            firstSaveStarted.complete();
            await releaseFirstSave.future;
            throw _ForcedRollback();
          };

          final editFuture = service.supersedeForEdit(
            token: orig.value,
            editedArguments: const {'amount_minor': 220},
            editedPreview: const {'summary': 'EditFail', 'changes': <Object?>[]},
          );
          final editExpectation = expectLater(
            editFuture,
            throwsA(isA<_ForcedRollback>()),
          );

          await firstSaveStarted.future;

          var commitCompleted = false;
          final commitFuture = service
              .commit(
                token: orig.value,
                arguments: const {'amount_minor': 100},
              )
              .whenComplete(() {
                commitCompleted = true;
              });

          await pumpEventQueue();
          expect(commitCompleted, isFalse);

          releaseFirstSave.complete();
          await editExpectation;
          final committed = await commitFuture;
          expect(committed.proposalId, orig.proposalId);
          expect(records.records.length, 1);
        }
      },
    );
  });
}

final class _StaticActor implements AuthenticatedActorProvider {
  _StaticActor(this._actor);
  final AuthenticatedActor _actor;
  @override
  Future<AuthenticatedActor> currentActor() async => _actor;
}

final class _StaticDescriptor implements ToolDescriptorRegistry {
  _StaticDescriptor(this._descriptor);
  final ToolDescriptor _descriptor;
  @override
  Future<ToolDescriptor?> descriptor(String toolName) async =>
      toolName == _descriptor.name ? _descriptor : null;
}

final class _StaticContext implements AuthorizationContextResolver {
  _StaticContext(this._context);
  final AuthorizationContext _context;
  @override
  Future<AuthorizationContext> resolveContext(
    AuthenticatedActor actor,
    String actionId,
    String toolName,
  ) async => _context;
}

final class _StaticPolicy implements ConfirmationPolicyResolver {
  _StaticPolicy(this._policy);
  final ResolvedPolicy _policy;
  @override
  Future<ResolvedPolicy?> resolvePolicy(
    AuthenticatedActor actor,
    AuthorizationContext context,
    String actionId,
    String toolName,
  ) async => _policy;
}

final class _SqlTestRecordStore
    implements TransactionalConfirmationRecordStore {
  _SqlTestRecordStore(this._db);

  final SqlExecutor _db;
  int? failOnVersion;

  @override
  Future<void> save(ConfirmationRecord record) => _saveOn(_db, record);

  @override
  Future<void> saveInTx(ConfirmationRecord record, SqlExecutor ambientTx) =>
      _saveOn(ambientTx, record);

  Future<void> _saveOn(SqlExecutor executor, ConfirmationRecord record) async {
    if (failOnVersion != null &&
        record.proposal.proposalVersion == failOnVersion) {
      throw _ForcedRollback();
    }
    await executor.execute('UPSERT_CONFIRMATION_RECORD', {'record': record});
  }

  @override
  Future<ConfirmationRecord?> record(String proposalId, int proposalVersion) =>
      _loadOn(_db, proposalId, proposalVersion);

  @override
  Future<ConfirmationRecord?> recordInTx(
    String proposalId,
    int proposalVersion,
    SqlExecutor ambientTx,
  ) => _loadOn(ambientTx, proposalId, proposalVersion);

  Future<ConfirmationRecord?> _loadOn(
    SqlExecutor executor,
    String proposalId,
    int proposalVersion,
  ) async {
    final res = await executor.execute('SELECT_CONFIRMATION_RECORD', {
      'proposal_id': proposalId,
      'proposal_version': proposalVersion,
    });
    if (res.rows.isEmpty) return null;
    return res.rows.first['record'] as ConfirmationRecord?;
  }
}

final class _NonTransactionalSqlExecutor implements SqlExecutor {
  _NonTransactionalSqlExecutor(this._delegate);

  final SqlExecutor _delegate;

  @override
  Future<SqlQueryResult> execute(String sql, Map<String, Object?> params) =>
      _delegate.execute(sql, params);
}

final class _DeferredOnlyTransactionalExecutor
    implements TransactionalSqlExecutor {
  _DeferredOnlyTransactionalExecutor(this._delegate);

  final TransactionalSqlExecutor _delegate;

  @override
  Future<SqlQueryResult> execute(String sql, Map<String, Object?> params) =>
      _delegate.execute(sql, params);

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor session) body) =>
      _delegate.transaction(body);
}

final class _FailingInMemoryRecordStore
    implements AtomicConfirmationRecordStore {
  final Map<String, ConfirmationRecord> _records = {};
  bool Function(ConfirmationRecord record)? failPredicate;
  Future<void> Function(
    ConfirmationRecord supersededOriginal,
    ConfirmationRecord successor,
  )?
  onSaveSupersede;

  Map<String, ConfirmationRecord> get records => _records;

  @override
  Future<void> save(ConfirmationRecord record) async {
    if (failPredicate?.call(record) == true) {
      throw _ForcedRollback();
    }
    _records['${record.proposal.proposalId}:${record.proposal.proposalVersion}'] =
        record;
  }

  @override
  Future<void> saveSupersede({
    required ConfirmationRecord supersededOriginal,
    required ConfirmationRecord successor,
  }) async {
    if (onSaveSupersede != null) {
      await onSaveSupersede!(supersededOriginal, successor);
    }
    if (failPredicate?.call(supersededOriginal) == true ||
        failPredicate?.call(successor) == true) {
      throw _ForcedRollback();
    }
    _records['${supersededOriginal.proposal.proposalId}:${supersededOriginal.proposal.proposalVersion}'] =
        supersededOriginal;
    _records['${successor.proposal.proposalId}:${successor.proposal.proposalVersion}'] =
        successor;
  }

  @override
  Future<ConfirmationRecord?> record(
    String proposalId,
    int proposalVersion,
  ) async => _records['$proposalId:$proposalVersion'];
}

final class _PlainInMemoryRecordStore implements ConfirmationRecordStore {
  final Map<String, ConfirmationRecord> _records = {};

  @override
  Future<void> save(ConfirmationRecord record) async {
    _records['${record.proposal.proposalId}:${record.proposal.proposalVersion}'] =
        record;
  }

  @override
  Future<ConfirmationRecord?> record(
    String proposalId,
    int proposalVersion,
  ) async => _records['$proposalId:$proposalVersion'];
}

final class _DelegatingTokenStore implements ConfirmationTokenStore {
  _DelegatingTokenStore(this._delegate);

  final ConfirmationTokenStore _delegate;

  @override
  Future<TokenConsumeAdmission> consume({
    required String tenantId,
    required String tokenId,
    required String tokenDigestHex,
    required TokenPurpose purpose,
    required DateTime expiresAt,
    required DateTime now,
    SqlExecutor? ambientTx,
  }) => _delegate.consume(
    tenantId: tenantId,
    tokenId: tokenId,
    tokenDigestHex: tokenDigestHex,
    purpose: purpose,
    expiresAt: expiresAt,
    now: now,
    ambientTx: ambientTx,
  );

  @override
  Future<void> refineOutcome({
    required String tenantId,
    required String tokenId,
    required TokenConsumeOutcome outcome,
    SqlExecutor? ambientTx,
  }) => _delegate.refineOutcome(
    tenantId: tenantId,
    tokenId: tokenId,
    outcome: outcome,
    ambientTx: ambientTx,
  );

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
  }) => _delegate.supersede(
    tenantId: tenantId,
    tokenId: tokenId,
    tokenDigestHex: tokenDigestHex,
    purpose: purpose,
    supersededByTokenId: supersededByTokenId,
    expiresAt: expiresAt,
    now: now,
    ambientTx: ambientTx,
  );

  @override
  Future<int> cleanup({required DateTime now, required Duration retention}) =>
      _delegate.cleanup(now: now, retention: retention);
}

final class _NoApprovals implements ApprovalEvidenceReader {
  @override
  Future<ApprovalEvidence?> read(ConfirmationRecord record) async => null;
}

final class _AllowAll implements ConfirmationAuthorizer {
  @override
  Future<AuthorizationDecision> authorize(AuthorizationRequest request) async =>
      const AuthorizationDecision.allow();
}
