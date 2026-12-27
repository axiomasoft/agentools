import 'dart:convert';

import 'validators.dart';

final class UsageEvent {
  final Map<String, Object?> _data;
  final String hash;

  UsageEvent._(Map<String, Object?> data)
    : _data = copyJsonObject(data),
      hash = hashUsageEnvelope(
        requireNonEmptyText(data['tenant_ref']),
        'canonical-usage-event',
        data,
      );

  factory UsageEvent.fromJson(Map<String, Object?> input) {
    final data = copyJsonObject(input);
    requireExactKeys(data, [
      'schema_version',
      'event_id',
      'source',
      'tenant_ref',
      'actor_ref',
      'subject_ref',
      'assistant_session_ref',
      'turn_ref',
      'run_ref',
      'business_operation_ref',
      'deployment_ref',
      'model_revision',
      'correlation_id',
      'certainty',
      'occurred_at',
      'units',
      'provider_amount',
      'estimate',
      'pricing_version',
      'supersedes_event_id',
    ]);
    if (data['schema_version'] != '1') {
      throw ArgumentError('Unknown usage schema');
    }
    for (final key in [
      'event_id',
      'tenant_ref',
      'assistant_session_ref',
      'turn_ref',
      'run_ref',
      'business_operation_ref',
      'deployment_ref',
      'correlation_id',
    ]) {
      requireNonEmptyText(data[key]);
    }
    for (final key in [
      'actor_ref',
      'subject_ref',
      'model_revision',
      'pricing_version',
      'supersedes_event_id',
    ]) {
      if (data[key] != null) requireNonEmptyText(data[key]);
    }
    final source = requireJsonObject(data['source']);
    requireExactKeys(source, [
      'kind',
      'invocation_id',
      'usage_version',
      'producer',
      'mapping_ref',
    ]);
    if (source['kind'] != 'agentools.invocation' ||
        !['transport', 'sdk_hook'].contains(source['producer'])) {
      throw ArgumentError('Unknown usage source');
    }
    requireNonEmptyText(source['invocation_id']);
    requireNonEmptyText(source['mapping_ref']);
    final version = requireUsageInteger(source['usage_version']);
    if (version == 0 ||
        ((version == 1) != (data['supersedes_event_id'] == null)) ||
        data['supersedes_event_id'] == data['event_id']) {
      throw ArgumentError('Immutable correction chain required');
    }
    if (![
      'preliminary',
      'final',
      'partial',
      'unknown',
    ].contains(data['certainty'])) {
      throw ArgumentError('Unknown certainty');
    }
    data['occurred_at'] = normalizeUtcInstant(data['occurred_at']);
    final units = validateUsageUnits(requireJsonObject(data['units']));
    validateUsageAmount(data['provider_amount']);
    validateUsageAmount(data['estimate'], estimate: true);
    if (data['certainty'] == 'unknown' &&
        (data['provider_amount'] != null ||
            jsonEncode(units) !=
                jsonEncode(
                  unknownUsageUnits(units['request_count'] as int?),
                ))) {
      throw ArgumentError('Unknown actuals cannot be fabricated');
    }
    return UsageEvent._(data);
  }

  Map<String, Object?> toJson() => copyJsonObject(_data);
  Map<String, Object?> get units => requireJsonObject(toJson()['units']);
  String get tenant => requireNonEmptyText(_data['tenant_ref']);
  String get eventId => requireNonEmptyText(_data['event_id']);
  String get invocation =>
      requireNonEmptyText(requireJsonObject(_data['source'])['invocation_id']);
  int get version =>
      requireUsageInteger(requireJsonObject(_data['source'])['usage_version']);
  String get operation => jsonEncode([tenant, invocation]);
  String get acknowledgement => 'usage-ack:${hash.substring(8)}';

  Map<String, Object?> binding() {
    final data = toJson();
    for (final key in [
      'schema_version',
      'event_id',
      'source',
      'occurred_at',
      'certainty',
      'units',
      'provider_amount',
      'estimate',
      'pricing_version',
      'supersedes_event_id',
    ]) {
      data.remove(key);
    }
    data['producer'] = requireJsonObject(_data['source'])['producer'];
    return data;
  }
}
