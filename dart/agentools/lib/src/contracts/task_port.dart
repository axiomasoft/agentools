import '../ops/remote_task_status.dart';

/// Task-backed long operations use this port; transport lives outside core (LOP-1).
abstract interface class TaskPort {
  /// Returns the current counterparty task status for [taskId], or `null`
  /// when the counterparty reports a status outside [RemoteTaskStatus].
  Future<RemoteTaskStatus?> pollStatus(String taskId);
}
