import '../journal/action_event_kind.dart';

import 'dart:convert';

import '../contracts/event_store.dart';
import '../journal/action_event.dart';
import '../journal/actor.dart';
import '../journal/event_id_collision.dart';
import '../journal/journal_hash_chain.dart';
import '../journal/version_conflict.dart';
import '../schema/canonicalizer.dart';
import 'append_result.dart';
import 'event_store_failure.dart';
import 'event_store_support.dart';
import 'event_stream_page.dart';
import 'sql_executor.dart';
import 'uncommitted_event.dart';

/// Injected-SQL EventStore. Production SQL adapters assign IDENTITY global_position.
final class SqlEventStore implements EventStore {
  SqlEventStore(this._executor, {Canonicalizer? canonicalizer})
    : _canonicalizer = canonicalizer ?? Canonicalizer();

  final TransactionalSqlExecutor _executor;
  final Canonicalizer _canonicalizer;

  static const lockHeaderSql = '''
INSERT INTO agentools_event_streams (tenant_id, action_id, current_seq)
VALUES (@tenant_id, @action_id, 0)
ON CONFLICT (tenant_id, action_id) DO NOTHING
''';

  static const selectHeaderSql = '''
SELECT current_seq
FROM agentools_event_streams
WHERE tenant_id = @tenant_id AND action_id = @action_id
FOR UPDATE
''';

  static const lookupSql = '''
SELECT event_id, action_id, seq, content_hash
FROM agentools_events
WHERE tenant_id = @tenant_id AND event_id = @event_id
''';

  static const insertEventSql = '''
INSERT INTO agentools_events (
  tenant_id, action_id, seq, event_id, kind, event_version, spec_rev,
  actor_type, actor_id, ts, ts_text, payload_json, epoch, prev_hash, content_hash, expected_prev_seq
) VALUES (
  @tenant_id, @action_id, @seq, @event_id, @kind, @event_version, @spec_rev,
  @actor_type, @actor_id, @ts, @ts_text, @payload_json, @epoch, @prev_hash, @content_hash, @expected_prev_seq
)
RETURNING seq, global_position
''';

  static const updateHeaderSql = '''
UPDATE agentools_event_streams
SET current_seq = @current_seq
WHERE tenant_id = @tenant_id AND action_id = @action_id
''';

  static const loadSql = '''
SELECT event_id, action_id, seq, expected_prev_seq, ts_text, actor_type, actor_id,
       kind, event_version, spec_rev, epoch, prev_hash, payload_json
FROM agentools_events
WHERE tenant_id = @tenant_id AND action_id = @action_id AND seq > @after_seq
ORDER BY seq ASC
LIMIT @limit
''';

  static const tailHashSql = '''
SELECT event_id, action_id, seq, expected_prev_seq, ts_text, actor_type, actor_id,
       kind, event_version, spec_rev, epoch, prev_hash, payload_json
FROM agentools_events
WHERE tenant_id = @tenant_id AND action_id = @action_id
ORDER BY seq DESC
LIMIT 1
''';

  static const positionSql = '''
SELECT global_position
FROM agentools_events
WHERE tenant_id = @tenant_id AND event_id = @event_id
''';

  @override
  Future<AppendResult> append(
    String tenantId,
    String actionId,
    int expectedPrevSeq,
    List<UncommittedEvent> events, {
    SqlExecutor? ambientTx,
  }) async {
    final rules = EventStoreSupport(canonicalizer: _canonicalizer);
    rules.assertAppendable(tenantId, actionId, events);
    final hashes = [
      for (final event in events) rules.contentHash(tenantId, actionId, event),
    ];
    if (ambientTx != null) {
      return _appendInSession(
        ambientTx,
        tenantId,
        actionId,
        expectedPrevSeq,
        events,
        hashes,
      );
    }
    return _executor.transaction(
      (session) => _appendInSession(
        session,
        tenantId,
        actionId,
        expectedPrevSeq,
        events,
        hashes,
      ),
    );
  }

  Future<AppendResult> _appendInSession(
    SqlExecutor session,
    String tenantId,
    String actionId,
    int expectedPrevSeq,
    List<UncommittedEvent> events,
    List<String> hashes,
  ) async {
    await session.execute(lockHeaderSql, {
      'tenant_id': tenantId,
      'action_id': actionId,
    });
    final header = await session.execute(selectHeaderSql, {
      'tenant_id': tenantId,
      'action_id': actionId,
    });
    final actual = header.rows.isEmpty
        ? 0
        : (header.rows.first['current_seq'] as num?)?.toInt() ?? 0;
    final existing = <int, Map<String, Object?>>{};
    for (var index = 0; index < events.length; index++) {
      final found = await session.execute(lookupSql, {
        'tenant_id': tenantId,
        'event_id': events[index].eventId,
      });
      if (found.rows.isNotEmpty) {
        existing[index] = found.rows.first;
      }
    }
    return existing.isEmpty
        ? _insertAll(
            session,
            tenantId,
            actionId,
            actual,
            expectedPrevSeq,
            events,
            hashes,
          )
        : _classifyReplay(
            session,
            tenantId,
            actionId,
            expectedPrevSeq,
            actual,
            events,
            hashes,
            existing,
          );
  }

  @override
  Future<EventStreamPage> load(
    String tenantId,
    String actionId, {
    int afterSeq = 0,
    int limit = EventStoreSupport.defaultPage,
    SqlExecutor? ambientTx,
  }) async {
    if (tenantId.isEmpty || actionId.isEmpty) {
      throw EventStoreFailure.streamIdentity();
    }
    if (afterSeq < 0) {
      throw ArgumentError.value(afterSeq, 'afterSeq', 'must be >= 0');
    }
    if (limit < 1 || limit > EventStoreSupport.maxPage) {
      throw EventStoreFailure.pageLimit(limit);
    }
    final executor = ambientTx ?? _executor;
    final result = await executor.execute(loadSql, {
      'tenant_id': tenantId,
      'action_id': actionId,
      'after_seq': afterSeq,
      'limit': limit + 1,
    });
    final hasMore = result.rows.length > limit;
    final page = result.rows.take(limit).map(_hydrate).toList();
    return EventStreamPage(
      events: page,
      lastSeq: page.isEmpty ? afterSeq : page.last.seq,
      hasMore: hasMore,
    );
  }

  Future<AppendResult> _insertAll(
    SqlExecutor session,
    String tenantId,
    String actionId,
    int actual,
    int expectedPrevSeq,
    List<UncommittedEvent> events,
    List<String> hashes,
  ) async {
    if (expectedPrevSeq != actual) {
      throw VersionConflict(expected: expectedPrevSeq, actual: actual);
    }
    final chain = JournalHashChain(_canonicalizer);
    ActionEvent? previous = await _tailEvent(session, tenantId, actionId);
    var lastPosition = 0;
    for (var index = 0; index < events.length; index++) {
      final event = events[index];
      final seq = actual + index + 1;
      final committed = ActionEvent(
        eventId: event.eventId,
        actionId: actionId,
        seq: seq,
        expectedPrevSeq: actual + index,
        timestamp: event.timestamp,
        actor: event.actor,
        kind: JournalEventKind.fromWire(event.kind),
        eventVersion: event.eventVersion,
        specRevision: event.specRevision,
        payload: event.payload,
        epoch: event.epoch,
        previousHash: previous == null ? null : chain.hash(previous),
      );
      final inserted = await session.execute(insertEventSql, {
        'tenant_id': tenantId,
        'action_id': actionId,
        'seq': seq,
        'event_id': event.eventId,
        'kind': event.kind,
        'event_version': event.eventVersion,
        'spec_rev': event.specRevision,
        'actor_type': event.actor.type,
        'actor_id': event.actor.id,
        'ts': event.timestamp,
        'ts_text': event.timestamp,
        'payload_json': jsonEncode(event.payload),
        'epoch': event.epoch,
        'prev_hash': committed.previousHash,
        'content_hash': hashes[index],
        'expected_prev_seq': actual + index,
      });
      lastPosition = (inserted.rows.first['global_position'] as num).toInt();
      previous = committed;
    }
    await session.execute(updateHeaderSql, {
      'tenant_id': tenantId,
      'action_id': actionId,
      'current_seq': actual + events.length,
    });
    return AppendResult(
      firstSeq: actual + 1,
      lastSeq: actual + events.length,
      lastGlobalPosition: lastPosition,
      outcome: AppendResult.appended,
    );
  }

  Future<AppendResult> _classifyReplay(
    SqlExecutor session,
    String tenantId,
    String actionId,
    int expectedPrevSeq,
    int actual,
    List<UncommittedEvent> events,
    List<String> hashes,
    Map<int, Map<String, Object?>> existing,
  ) async {
    if (existing.length != events.length) {
      for (final entry in existing.entries) {
        if (entry.value['content_hash'] != hashes[entry.key]) {
          throw EventIdCollision(events[entry.key].eventId);
        }
      }
      throw EventStoreFailure.partialOverlap();
    }
    for (var index = 0; index < events.length; index++) {
      final row = existing[index]!;
      if (row['content_hash'] != hashes[index] ||
          row['action_id'] != actionId) {
        throw EventIdCollision(events[index].eventId);
      }
    }
    final firstSeq = (existing[0]!['seq'] as num).toInt();
    for (var index = 0; index < events.length; index++) {
      if ((existing[index]!['seq'] as num).toInt() != firstSeq + index) {
        throw EventStoreFailure.partialOverlap();
      }
    }
    if (firstSeq != expectedPrevSeq + 1) {
      throw VersionConflict(expected: expectedPrevSeq, actual: actual);
    }
    final position = await session.execute(positionSql, {
      'tenant_id': tenantId,
      'event_id': events.last.eventId,
    });
    return AppendResult(
      firstSeq: firstSeq,
      lastSeq: firstSeq + events.length - 1,
      lastGlobalPosition: (position.rows.first['global_position'] as num)
          .toInt(),
      outcome: AppendResult.idempotentReplay,
    );
  }

  Future<ActionEvent?> _tailEvent(
    SqlExecutor session,
    String tenantId,
    String actionId,
  ) async {
    final result = await session.execute(tailHashSql, {
      'tenant_id': tenantId,
      'action_id': actionId,
    });
    if (result.rows.isEmpty) {
      return null;
    }
    return _hydrate(result.rows.first);
  }

  ActionEvent _hydrate(Map<String, Object?> row) {
    final rawPayload = row['payload_json'];
    final Object? payload = rawPayload is String
        ? jsonDecode(rawPayload)
        : rawPayload;
    if (payload is! Map) {
      throw const FormatException('Event payload_json must decode to a map.');
    }
    return ActionEvent(
      eventId: row['event_id'] as String,
      actionId: row['action_id'] as String,
      seq: (row['seq'] as num).toInt(),
      expectedPrevSeq: (row['expected_prev_seq'] as num).toInt(),
      timestamp: row['ts_text'] as String,
      actor: Actor(
        type: row['actor_type'] as String,
        id: row['actor_id'] as String,
      ),
      kind: JournalEventKind.fromWire(row['kind'] as String),
      eventVersion: (row['event_version'] as num).toInt(),
      specRevision: row['spec_rev'] as String,
      payload: Map<String, dynamic>.from(payload),
      epoch: (row['epoch'] as num?)?.toInt(),
      previousHash: row['prev_hash'] as String?,
    );
  }
}
