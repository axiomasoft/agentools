import '../confirmation/confirmation_record.dart';
import '../persistence/sql_executor.dart';

/// Journal-backed authoritative confirmation-record projection seam.
abstract interface class ConfirmationRecordStore {
  Future<void> save(ConfirmationRecord record);

  Future<ConfirmationRecord?> record(String proposalId, int proposalVersion);
}

/// Optional extension for [ConfirmationRecordStore] implementations that
/// participate in an external [SqlExecutor] ambient transaction.
abstract interface class TransactionalConfirmationRecordStore
    implements ConfirmationRecordStore {
  Future<void> saveInTx(ConfirmationRecord record, SqlExecutor ambientTx);

  Future<ConfirmationRecord?> recordInTx(
    String proposalId,
    int proposalVersion,
    SqlExecutor ambientTx,
  );
}

/// Optional extension for non-SQL [ConfirmationRecordStore] implementations
/// that persist the superseded original record and successor record as a single
/// all-or-nothing transition.
abstract interface class AtomicConfirmationRecordStore
    implements ConfirmationRecordStore {
  /// Atomically persists both [supersededOriginal] and [successor], or throws
  /// without modifying stored records.
  Future<void> saveSupersede({
    required ConfirmationRecord supersededOriginal,
    required ConfirmationRecord successor,
  });
}
