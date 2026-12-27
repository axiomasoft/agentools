import 'types.dart';
import 'validators.dart';

final class UsageAdmissionResult {
  final Map<String, Object?> _data;

  UsageAdmissionResult._(Map<String, Object?> data)
    : _data = copyJsonObject(data);

  factory UsageAdmissionResult.fromJson(Map<String, Object?> data) {
    requireExactKeys(data, [
      'status',
      'admission_ref',
      'reservation_ref',
      'expires_at',
      'owner_revision',
      'limits',
      'reason',
      'retry_after',
    ]);
    final status = UsageAdmissionStatus.parse(
      requireNonEmptyText(data['status']),
    );
    if (data['owner_revision'] is! String) {
      throw ArgumentError('Owner revision required');
    }
    if (status == UsageAdmissionStatus.admitted) {
      requireNonEmptyText(data['admission_ref']);
      normalizeUtcInstant(data['expires_at']);
      requireNonEmptyText(data['owner_revision']);
    }
    if (status == UsageAdmissionStatus.denied ||
        status == UsageAdmissionStatus.unavailable ||
        status == UsageAdmissionStatus.unknown) {
      requireNonEmptyText(data['reason']);
    }
    for (final key in ['admission_ref', 'reservation_ref', 'reason']) {
      if (data[key] != null) requireNonEmptyText(data[key]);
    }
    for (final key in ['expires_at', 'retry_after']) {
      if (data[key] != null) normalizeUtcInstant(data[key]);
    }
    for (final entry in requireJsonObject(data['limits']).entries) {
      requireNonEmptyText(entry.key);
      requireUsageInteger(entry.value);
    }
    return UsageAdmissionResult._(data);
  }

  UsageAdmissionStatus get status =>
      UsageAdmissionStatus.parse(requireNonEmptyText(_data['status']));

  bool permits(String now) =>
      status == UsageAdmissionStatus.admitted &&
      DateTime.parse(normalizeUtcInstant(now))
          .isBefore(DateTime.parse(requireNonEmptyText(_data['expires_at'])));
}
