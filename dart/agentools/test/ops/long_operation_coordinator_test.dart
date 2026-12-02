import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  late Actor actor;

  setUp(() {
    actor = Actor(type: 'agent', id: 'agent-fina-1');
  });

  // LOP-1, LOP-2; both paths are declared without making tasks mandatory.
  test('supports task and synchronous paths', () {
    final coordinator = LongOperationCoordinator();

    expect(coordinator.availablePaths(), [
      LongOperationPath.taskBacked,
      LongOperationPath.synchronous,
    ]);
  });

  // LOP-10; task id is journaled before the first status observation.
  test('records task binding before first observation', () {
    final journal = _baseJournal(actor);
    final coordinator = LongOperationCoordinator();
    final binding = TaskBinding(
      actionId: 'act-1',
      taskId: 'task-99',
      channel: 'poll',
    );

    coordinator.bindTask(journal, binding);
    coordinator.observeTaskStatus(journal, RemoteTaskStatus.working);

    final kinds = journal.journal().events.map((event) => event.kind).toList();
    expect(kinds, ['action_created', 'action_started', 'task_bound']);
  });

  // LOP-10; binding after observation is rejected.
  test('rejects late task binding', () {
    final journal = _baseJournal(actor);
    final coordinator = LongOperationCoordinator();
    coordinator.observeTaskStatus(journal, RemoteTaskStatus.working);

    expect(
      () => coordinator.bindTask(
        journal,
        TaskBinding(actionId: 'act-1', taskId: 'task-late'),
      ),
      throwsStateError,
    );
  });

  // LOP-3, LOP-5; synchronous path observes progress via action state without task events.
  test('synchronous path uses action state without task binding', () {
    final journal = _baseJournal(actor);
    final coordinator = LongOperationCoordinator();
    coordinator.runSynchronously(journal, [
      (
        kind: 'effect_requested',
        payload: {'effect_id': 'eff-sync-1', 'tool_name': 'pay'},
      ),
    ]);

    final state = journal.journal().state();
    expect(state.status, ActionStatus.applying);
    for (final event in journal.journal().events) {
      expect(event.kind, isNot('task_bound'));
    }
  });

  // LOP-15, LOP-16; unresolved effects move to reconciliation after binding loss.
  test('binding loss with unresolved effect requires reconciliation', () {
    final journal = _baseJournal(actor);
    journal.append(
      'effect_requested',
      payload: {'effect_id': 'eff-1', 'tool_name': 'pay'},
      eventEpoch: 1,
    );
    final coordinator = LongOperationCoordinator();
    coordinator.bindTask(
      journal,
      TaskBinding(actionId: 'act-1', taskId: 'task-1'),
    );
    coordinator.recordBindingLost(
      journal,
      TaskBinding(actionId: 'act-1', taskId: 'task-1', lostReason: 'expired'),
    );

    expect(
      journal.journal().state().status,
      ActionStatus.reconciliationRequired,
    );
  });

  // LOP-20, LOP-23; cancellation request does not finish the action synchronously.
  test('cancellation request leaves action running', () {
    final journal = _baseJournal(actor);
    journal.append(
      'effect_requested',
      payload: {'effect_id': 'eff-1', 'tool_name': 'pay'},
      eventEpoch: 1,
    );
    final coordinator = LongOperationCoordinator();
    coordinator.requestCancellation(journal);

    final state = journal.journal().state();
    expect(state.status, ActionStatus.applying);
    expect(state.cancellationRequested, isTrue);
  });

  // LOP-12; a terminal task status finishes the bound action.
  test('completed task status completes the action', () {
    final journal = _baseJournal(actor);
    final coordinator = LongOperationCoordinator();
    coordinator.bindTask(
      journal,
      TaskBinding(actionId: 'act-1', taskId: 'task-1'),
    );
    coordinator.observeTaskStatus(journal, RemoteTaskStatus.completed);

    expect(journal.journal().state().status, ActionStatus.completed);
  });

  // LOP-12; a status outside the known set appends nothing.
  test('unknown task status leaves the journal unchanged', () {
    final journal = _baseJournal(actor);
    final coordinator = LongOperationCoordinator();
    coordinator.bindTask(
      journal,
      TaskBinding(actionId: 'act-1', taskId: 'task-1'),
    );
    final before = journal.journal().events.length;

    coordinator.observeTaskStatus(
      journal,
      RemoteTaskStatus.tryParse('paused_by_vendor'),
    );

    expect(journal.journal().events, hasLength(before));
  });

  // LOP-10; only `working` may be observed before the task is bound.
  test('unbound non-working status is rejected', () {
    final journal = _baseJournal(actor);
    final coordinator = LongOperationCoordinator();

    expect(
      () => coordinator.observeTaskStatus(journal, RemoteTaskStatus.failed),
      throwsStateError,
    );
  });

  // LOP-14; input_required while an effect is unresolved is a typed error.
  test('input_required while applying is a typed mapping failure', () {
    final journal = _baseJournal(actor);
    journal.append(
      'effect_requested',
      payload: {'effect_id': 'eff-1', 'tool_name': 'pay'},
      eventEpoch: 1,
    );

    expect(
      () => TaskStatusMapper().map(
        RemoteTaskStatus.inputRequired,
        journal.journal().state(),
      ),
      throwsA(
        isA<TaskStatusMappingException>().having(
          (failure) => failure.result.error?.code,
          'code',
          OpsErrorCodes.taskInputRequiredWhileApplying,
        ),
      ),
    );
  });

  // LOP-25; a cancelled task does not cancel an action with an open effect.
  test('cancelled task status waits for an unresolved effect', () {
    final journal = _baseJournal(actor);
    journal.append(
      'effect_requested',
      payload: {'effect_id': 'eff-1', 'tool_name': 'pay'},
      eventEpoch: 1,
    );

    expect(
      TaskStatusMapper().map(
        RemoteTaskStatus.cancelled,
        journal.journal().state(),
      ),
      isEmpty,
    );
  });

  test('task status wire values round-trip', () {
    for (final status in RemoteTaskStatus.values) {
      expect(RemoteTaskStatus.tryParse(status.wireValue), status);
    }
    expect(RemoteTaskStatus.tryParse('inputRequired'), isNull);
  });

  // LOP-7; fractional progress fields are forbidden in long-operation payloads.
  test('rejects fractional progress claims', () {
    final coordinator = LongOperationCoordinator();

    expect(
      () => coordinator.assertNoFractionalProgressClaims({
        ['per', 'cent'].join(): 50,
      }),
      throwsArgumentError,
    );
  });
}

JournalAppender _baseJournal(Actor actor) {
  final appender = JournalAppender(
    store: InMemoryEventStore(),
    tenantId: 'tenant-test',
    actionId: 'act-1',
    actor: actor,
    clock: FixedClock(DateTime.parse('2026-08-05T10:00:02Z')),
  );
  appender.append('action_created');
  appender.append('action_started');
  return appender;
}
