import '../idempotency/idempotency_acquisition.dart';
import '../idempotency/idempotency_lease.dart';
import '../idempotency/idempotency_request.dart';
import '../idempotency/stored_result_digest.dart';
import '../idempotency/stored_tool_result.dart';
import '../persistence/sql_executor.dart';

/// Fenced deduplication persistence. Production stores must CAS on lease_token.
abstract interface class IdempotencyStore {
  Future<IdempotencyAcquisition> acquire(
    IdempotencyRequest request,
    DateTime now,
    Duration leaseDuration, {
    SqlExecutor? ambientTx,
  });

  Future<IdempotencyLease> heartbeat(
    IdempotencyLease lease,
    DateTime now,
    Duration leaseDuration, {
    SqlExecutor? ambientTx,
  });

  Future<void> complete(
    IdempotencyLease lease,
    StoredToolResult result,
    StoredResultDigest digest,
    DateTime now, {
    SqlExecutor? ambientTx,
  });

  Future<void> fail(
    IdempotencyLease lease,
    StoredToolResult result,
    StoredResultDigest digest,
    DateTime now, {
    SqlExecutor? ambientTx,
  });

  Future<int> cleanup(DateTime now);
}
