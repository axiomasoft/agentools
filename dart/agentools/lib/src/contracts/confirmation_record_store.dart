import '../confirmation/confirmation_record.dart';
import '../persistence/sql_executor.dart';

/// Journal-backed authoritative confirmation-record projection seam.
abstract interface class ConfirmationRecordStore {
  Future<void> save(ConfirmationRecord record, {SqlExecutor? ambientTx});

  Future<ConfirmationRecord?> record(
    String proposalId,
    int proposalVersion, {
    SqlExecutor? ambientTx,
  });
}
