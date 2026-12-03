import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  test('journal appender fifty appends one winner', () async {
    final store = InMemoryEventStore();
    var winner = 0;
    var conflicts = 0;
    for (var i = 0; i < 50; i++) {
      final appender = JournalAppender(
        store: store,
        tenantId: 'tenant-gate',
        actionId: 'action-gate',
        actor: Actor(type: 'user', id: 'u-1'),
        clock: FixedClock(DateTime.parse('2026-09-20T10:00:00Z')),
      );
      try {
        await appender.append(ActionEventKind.actionCreated);
        winner++;
      } on VersionConflict {
        conflicts++;
      }
    }
    expect(winner, 1);
    expect(conflicts, 49);
  });

  test('snapshot hash mismatch discards snapshot not events', () async {
    final store = InMemoryEventStore();
    final appender = JournalAppender(
      store: store,
      tenantId: 'tenant-a',
      actionId: 'action-1',
      actor: Actor(type: 'user', id: 'u-1'),
      clock: FixedClock(DateTime.parse('2026-09-20T10:00:00Z')),
    );
    await appender.append(ActionEventKind.actionCreated);
    await appender.append(ActionEventKind.actionStarted);
    final journal = appender.journal();
    final first = journal.events.first;
    final hash = store.contentHash(
      'tenant-a',
      'action-1',
      UncommittedEvent(
        eventId: first.eventId,
        kind: first.kind.wire,
        eventVersion: 1,
        specRevision: 'v1',
        actor: Actor(type: 'user', id: 'u-1'),
        timestamp: '2026-09-20T10:00:00+00:00',
        payload: const {},
      ),
    );
    final snapshot = ActionSnapshot(
      state: journal.state(),
      specRevision: 'v1',
      contentHash: hash,
    );
    final mutated =
        '${hash.substring(0, hash.length - 1)}${hash.endsWith('a') ? 'b' : 'a'}';
    final restored = ActionSnapshot.restoreOrDiscard(
      snapshot: snapshot,
      expectedHash: mutated,
      journal: journal,
    );
    expect(restored.seq, journal.state().seq);
    expect((await store.load('tenant-a', 'action-1')).events, hasLength(2));
    expect(snapshot.matches(mutated), isFalse);
    expect(snapshot.matches(hash), isTrue);
  });
}
