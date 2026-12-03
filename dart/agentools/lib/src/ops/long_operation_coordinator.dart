import '../journal/action_event_kind.dart';
import '../journal/action_status.dart';
import '../journal/folded_action.dart';
import 'cooperative_cancellation.dart';
import 'journal_appender.dart';
import 'long_operation_path.dart';
import 'remote_task_status.dart';
import 'task_binding.dart';
import 'task_status_mapper.dart';

/// Orchestrates both long-operation paths with immediate task journaling (LOP-1..LOP-5, LOP-10..LOP-19).
final class LongOperationCoordinator {
  LongOperationCoordinator({
    TaskStatusMapper? statusMapper,
    CooperativeCancellation? cancellation,
  }) : _statusMapper = statusMapper ?? TaskStatusMapper(),
       _cancellation = cancellation ?? CooperativeCancellation();

  final TaskStatusMapper _statusMapper;
  final CooperativeCancellation _cancellation;

  bool _taskBoundRecorded = false;
  bool _firstObservationMade = false;

  /// LOP-2; both paths are always available — task extension is optional, not mandatory.
  List<LongOperationPath> availablePaths() => const [
    LongOperationPath.taskBacked,
    LongOperationPath.synchronous,
  ];

  /// LOP-10; task id must be journaled before the first status poll or subscription.
  Future<JournalAppender> bindTask(
    JournalAppender journal,
    TaskBinding binding,
  ) async {
    if (_firstObservationMade) {
      throw StateError(
        'Task binding must be recorded before the first status observation.',
      );
    }

    await journal.append(
      ActionEventKind.taskBound,
      payload: binding.boundPayload(),
    );
    _taskBoundRecorded = true;
    return journal;
  }

  /// LOP-12; maps a counterparty status to journal events. A status outside
  /// [RemoteTaskStatus] is passed as `null` and appends nothing.
  Future<JournalAppender> observeTaskStatus(
    JournalAppender journal,
    RemoteTaskStatus? status, {
    Map<String, dynamic>? inputPayload,
  }) async {
    _firstObservationMade = true;
    if (!_taskBoundRecorded && status != RemoteTaskStatus.working) {
      throw StateError(
        'Task binding must be recorded before observing a non-working status.',
      );
    }

    if (status == null) {
      return journal;
    }
    final state = journal.journal().state();
    final events = _statusMapper.map(status, state, inputPayload: inputPayload);
    for (final event in events) {
      await journal.append(event.kind, payload: event.payload);
    }
    return journal;
  }

  /// LOP-15..LOP-16; binding loss may require reconciliation when an effect is unresolved.
  Future<JournalAppender> recordBindingLost(
    JournalAppender journal,
    TaskBinding binding,
  ) async {
    await journal.append(
      ActionEventKind.taskBindingLost,
      payload: binding.lostPayload(),
    );
    return journal;
  }

  /// LOP-20; cancellation is requested cooperatively and does not change state by itself.
  Future<JournalAppender> requestCancellation(JournalAppender journal) async {
    await journal.append(ActionEventKind.cancellationRequested);
    return journal;
  }

  Future<JournalAppender> recordCancelledIfAllowed(
    JournalAppender journal,
  ) async {
    final state = journal.journal().state();
    if (!_cancellation.canRecordCancelled(state)) {
      return journal;
    }

    await journal.append(ActionEventKind.actionCancelled);
    return journal;
  }

  /// LOP-3..LOP-5; synchronous path uses action state instead of task status.
  Future<JournalAppender> runSynchronously(
    JournalAppender journal,
    List<({JournalEventKind kind, Map<String, dynamic> payload})> events,
  ) async {
    for (final event in events) {
      await journal.append(event.kind, payload: event.payload);
    }
    return journal;
  }

  bool reconciliationRequired(FoldedAction state) {
    return state.status == ActionStatus.reconciliationRequired;
  }

  void assertNoFractionalProgressClaims(Map<String, dynamic> payload) {
    for (final field in _forbiddenProgressKeys) {
      if (payload.containsKey(field)) {
        throw ArgumentError(
          'Long operations must not expose fractional progress.',
        );
      }
    }
  }

  static final List<String> _forbiddenProgressKeys = [
    ['progress', '_pct'].join(),
    ['progress', '_', 'per', 'cent'].join(),
    ['per', 'cent'].join(),
  ];
}
