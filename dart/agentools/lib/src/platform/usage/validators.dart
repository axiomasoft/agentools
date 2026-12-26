import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../schema/canonicalizer.dart';

const maxUsageInteger = 9007199254740991;
const usageUnitKeys = [
  'request_count',
  'input_uncached_tokens',
  'input_cache_read_tokens',
  'input_cache_write_tokens',
  'output_tokens',
  'reasoning_tokens',
  'audio_input_units',
  'audio_output_units',
  'audio_unit',
];

final _decimalPattern = RegExp(r'^(0|[1-9][0-9]*)(\.[0-9]+)?$');
final _instantPattern = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.(\d{1,6}))?Z$',
);
final _trailingZerosPattern = RegExp(r'0+$');
final _currencyPattern = RegExp(r'^[A-Z]{3}$');

Map<String, Object?> requireJsonObject(Object? value) {
  if (value is! Map<String, Object?>) throw ArgumentError('Object required');
  return value;
}

String requireNonEmptyText(Object? value) {
  if (value is! String || value.trim().isEmpty) {
    throw ArgumentError('Nonempty string required');
  }
  return value;
}

int requireUsageInteger(Object? value) {
  if (value is! int || value < 0 || value > maxUsageInteger) {
    throw ArgumentError('Nonnegative safe integer required');
  }
  return value;
}

String requireDecimalString(Object? value) {
  if (value is! String ||
      value.trim() != value ||
      value.length > 128 ||
      !_decimalPattern.hasMatch(value)) {
    throw ArgumentError('Exact decimal string required');
  }
  return value;
}

void requireExactKeys(Map<String, Object?> value, List<String> keys) {
  if (value.length != keys.length ||
      keys.any((key) => !value.containsKey(key))) {
    throw ArgumentError('Unknown or missing field');
  }
}

String normalizeUtcInstant(Object? value) {
  final raw = requireNonEmptyText(value);
  final match = _instantPattern.firstMatch(raw);
  if (match == null) throw ArgumentError('UTC instant required');
  final parsed = DateTime.parse(raw);
  if (parsed.toIso8601String().substring(0, 19) != raw.substring(0, 19)) {
    throw ArgumentError('Invalid UTC instant');
  }
  final fraction = (match.group(1) ?? '').replaceFirst(
    _trailingZerosPattern,
    '',
  );
  return '${raw.substring(0, 19)}${fraction.isEmpty ? '' : '.$fraction'}Z';
}

/// Deep-copies a JSON-compatible object graph without round-tripping through
/// `jsonDecode(jsonEncode(...))`.
Map<String, Object?> copyJsonObject(
  Map<String, Object?> value, {
  int maxDepth = 64,
}) => _copyMap(value, 0, maxDepth);

Map<String, Object?> _copyMap(
  Map<Object?, Object?> value,
  int depth,
  int maxDepth,
) {
  if (depth > maxDepth) {
    throw ArgumentError('JSON nesting limit');
  }
  final copy = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw ArgumentError('Object keys must be strings');
    }
    copy[key] = _copyValue(entry.value, depth + 1, maxDepth);
  }
  return copy;
}

Object? _copyValue(Object? value, int depth, int maxDepth) {
  if (depth > maxDepth) {
    throw ArgumentError('JSON nesting limit');
  }
  if (value == null || value is bool || value is int || value is String) {
    return value;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw ArgumentError('JSON numbers must be finite');
    }
    return value;
  }
  if (value is List) {
    return <Object?>[
      for (final item in value) _copyValue(item, depth + 1, maxDepth),
    ];
  }
  if (value is Map) {
    return _copyMap(value, depth, maxDepth);
  }
  throw ArgumentError('JSON data only');
}

String hashUsageEnvelope(String tenant, String domain, Object? payload) =>
    'sha-256:${sha256.convert(utf8.encode(Canonicalizer().canonicalize({'revision': 'platform/v1', 'tenant_id': tenant, 'domain': domain, 'payload': payload})))}';

Map<String, Object?>? validateUsageAmount(
  Object? raw, {
  bool estimate = false,
}) {
  if (raw == null) return null;
  final data = requireJsonObject(raw);
  requireExactKeys(
    data,
    estimate ? ['kind', 'amount', 'currency'] : ['amount', 'currency'],
  );
  if (estimate && data['kind'] != 'estimate') {
    throw ArgumentError('Estimate must be labeled');
  }
  requireDecimalString(data['amount']);
  if (!_currencyPattern.hasMatch(requireNonEmptyText(data['currency']))) {
    throw ArgumentError('Explicit currency required');
  }
  return copyJsonObject(data);
}

Map<String, Object?> validateUsageUnits(Map<String, Object?> raw) {
  requireExactKeys(raw, usageUnitKeys);
  for (final entry in raw.entries) {
    if (entry.value == null) continue;
    if (entry.key == 'audio_input_units' || entry.key == 'audio_output_units') {
      requireDecimalString(entry.value);
    } else if (entry.key == 'audio_unit') {
      requireNonEmptyText(entry.value);
    } else {
      requireUsageInteger(entry.value);
    }
  }
  final audio =
      raw['audio_input_units'] != null || raw['audio_output_units'] != null;
  if (audio != (raw['audio_unit'] != null)) {
    throw ArgumentError('Explicit audio unit required only for observed audio');
  }
  return {for (final key in usageUnitKeys) key: raw[key]};
}

Map<String, Object?> unknownUsageUnits(int? count) => {
  for (final key in usageUnitKeys) key: key == 'request_count' ? count : null,
};
