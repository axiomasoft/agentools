/// Status a counterparty reports for a task-backed long operation (LOP-12).
///
/// [wireValue] is the string MCP tasks put on the wire. Values outside this
/// set are not errors: [tryParse] returns `null` and callers ignore them.
enum RemoteTaskStatus {
  working('working'),
  inputRequired('input_required'),
  completed('completed'),
  failed('failed'),
  cancelled('cancelled');

  const RemoteTaskStatus(this.wireValue);

  final String wireValue;

  static RemoteTaskStatus? tryParse(String wireValue) {
    for (final status in values) {
      if (status.wireValue == wireValue) {
        return status;
      }
    }
    return null;
  }
}
