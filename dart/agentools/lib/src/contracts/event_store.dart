import '../persistence/append_result.dart';
import '../persistence/event_stream_page.dart';
import '../persistence/sql_executor.dart';
import '../persistence/uncommitted_event.dart';

/// Storage-assigned atomic batch journal. Callers never supply seq or global_position.
abstract interface class EventStore {
  Future<AppendResult> append(
    String tenantId,
    String actionId,
    int expectedPrevSeq,
    List<UncommittedEvent> events, {
    SqlExecutor? ambientTx,
  });

  Future<EventStreamPage> load(
    String tenantId,
    String actionId, {
    int afterSeq = 0,
    int limit = 500,
    SqlExecutor? ambientTx,
  });
}
