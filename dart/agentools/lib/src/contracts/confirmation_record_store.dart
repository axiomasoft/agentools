import '../confirmation/confirmation_record.dart';

/// Journal-backed authoritative confirmation-record projection seam.
abstract interface class ConfirmationRecordStore {
  Future<void> save(ConfirmationRecord record);

  Future<ConfirmationRecord?> record(String proposalId, int proposalVersion);
}
