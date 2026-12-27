import 'types.dart';
import 'validators.dart';

final class UsageMapping {
  final String ref;
  final Map<String, String> fields;
  final bool inputIncludesCacheRead;
  final UsageCacheWriteRelation cacheWriteRelation;
  final UsageReasoningRelation reasoningRelation;

  UsageMapping(
    this.ref,
    Map<String, String> fields,
    this.inputIncludesCacheRead,
    this.cacheWriteRelation,
    this.reasoningRelation,
  ) : fields = Map.unmodifiable(fields) {
    requireNonEmptyText(ref);
    for (final field in fields.entries) {
      if (![
        'input',
        'cache_read',
        'cache_write',
        'output',
        'reasoning',
        'audio_input',
        'audio_output',
        'audio_unit',
        'provider_amount',
      ].contains(field.key)) {
        throw ArgumentError('Unknown category');
      }
      requireNonEmptyText(field.value);
    }
  }

  factory UsageMapping.fromJson(Map<String, Object?> data) {
    final fields = requireJsonObject(data['fields'])
        .map((key, value) => MapEntry(key, requireNonEmptyText(value)));
    final includes = data['input_includes_cache_read'];
    if (includes is! bool) throw ArgumentError('Boolean overlap required');
    return UsageMapping(
      requireNonEmptyText(data['ref']),
      fields,
      includes,
      UsageCacheWriteRelation.parse(
        requireNonEmptyText(data['cache_write_relation']),
      ),
      UsageReasoningRelation.parse(
        requireNonEmptyText(data['reasoning_relation']),
      ),
    );
  }
}
