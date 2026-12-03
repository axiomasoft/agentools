import '../journal/action_event_kind.dart';
import '../errors/tool_execution_error.dart';
import '../errors/tool_execution_result.dart';
import '../journal/action_status.dart';
import '../journal/folded_action.dart';
import 'ops_error_codes.dart';
import 'remote_task_status.dart';

/// Maps counterparty task status to journal append instructions (LOP-12).
final class TaskStatusMapper {
  List<({JournalEventKind kind, Map<String, dynamic> payload})> map(
    RemoteTaskStatus status,
    FoldedAction state, {
    Map<String, dynamic>? inputPayload,
  }) {
    return switch (status) {
      RemoteTaskStatus.working => const [],
      RemoteTaskStatus.inputRequired => _mapInputRequired(state, inputPayload),
      RemoteTaskStatus.completed => [
        (kind: ActionEventKind.actionCompleted, payload: <String, dynamic>{}),
      ],
      RemoteTaskStatus.failed => [
        (kind: ActionEventKind.actionFailed, payload: <String, dynamic>{}),
      ],
      RemoteTaskStatus.cancelled => _mapCancelled(state),
    };
  }

  /// LOP-14; input_required during applying is a typed error, not clarification.
  List<({JournalEventKind kind, Map<String, dynamic> payload})>
  _mapInputRequired(FoldedAction state, Map<String, dynamic>? inputPayload) {
    if (state.status == ActionStatus.applying) {
      throw TaskStatusMappingException(
        ToolExecutionResult.failure(
          ToolExecutionError(
            code: OpsErrorCodes.taskInputRequiredWhileApplying,
            category: 'precondition',
            retryable: false,
            title:
                'Task requested input while an external effect was unresolved.',
          ),
        ),
      );
    }

    return [
      (
        kind: ActionEventKind.inputRecorded,
        payload:
            inputPayload ??
            <String, dynamic>{'name': 'task_input', 'value': null},
      ),
    ];
  }

  /// LOP-25; cancelled maps to action_cancelled only without unresolved effects.
  List<({JournalEventKind kind, Map<String, dynamic> payload})> _mapCancelled(
    FoldedAction state,
  ) {
    if (state.hasUnresolvedEffect()) {
      return const [];
    }

    return [
      (kind: ActionEventKind.actionCancelled, payload: <String, dynamic>{}),
    ];
  }
}

final class TaskStatusMappingException implements Exception {
  TaskStatusMappingException(this.result);

  final ToolExecutionResult result;

  @override
  String toString() => 'Task status mapping failed.';
}
