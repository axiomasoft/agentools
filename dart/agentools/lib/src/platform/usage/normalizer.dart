import 'event.dart';
import 'mapping.dart';
import 'types.dart';
import 'validators.dart';

final class UsageNormalizer {
  const UsageNormalizer();

  ({UsageEvent? event, bool telemetryOnly}) observe(
    Map<String, Object?> metadata,
    String invocation,
    int version,
    UsageProducer canonical,
    UsageProducer observer,
    UsageMapping mapping,
    Map<String, Object?> raw,
    bool? outboundProven,
  ) {
    if (canonical != observer) return (event: null, telemetryOnly: true);
    final count = outboundProven == null ? null : (outboundProven ? 1 : 0);
    var facts = unknownUsageUnits(count);
    Map<String, Object?>? amount;
    Object? field(String key) =>
        mapping.fields.containsKey(key) ? raw[mapping.fields[key]] : null;
    int? quantity(String key) =>
        field(key) == null ? null : requireUsageInteger(field(key));
    if (metadata['certainty'] != 'unknown') {
      var input = quantity('input');
      final read = quantity('cache_read');
      final write = quantity('cache_write');
      final output = quantity('output');
      final reasoning = quantity('reasoning');
      if (mapping.inputIncludesCacheRead) {
        if (input != null && read != null && read > input) {
          throw ArgumentError('Cached subset exceeds input');
        }
        input = input == null || read == null ? null : input - read;
      }
      if (mapping.cacheWriteRelation ==
              UsageCacheWriteRelation.subsetOfUncached &&
          input != null &&
          write != null &&
          write > input) {
        throw ArgumentError('Cache write subset exceeds input');
      }
      if (mapping.reasoningRelation == UsageReasoningRelation.subsetOfOutput &&
          output != null &&
          reasoning != null &&
          reasoning > output) {
        throw ArgumentError('Reasoning subset exceeds output');
      }
      final audioIn = field('audio_input') == null
          ? null
          : requireDecimalString(field('audio_input'));
      final audioOut = field('audio_output') == null
          ? null
          : requireDecimalString(field('audio_output'));
      facts = {
        'request_count': count,
        'input_uncached_tokens': input,
        'input_cache_read_tokens': read,
        'input_cache_write_tokens': write,
        'output_tokens': output,
        'reasoning_tokens': reasoning,
        'audio_input_units': audioIn,
        'audio_output_units': audioOut,
        'audio_unit': audioIn == null && audioOut == null
            ? null
            : field('audio_unit'),
      };
      amount = validateUsageAmount(field('provider_amount'));
    }
    return (
      event: UsageEvent.fromJson({
        ...metadata,
        'source': {
          'kind': 'agentools.invocation',
          'invocation_id': invocation,
          'usage_version': version,
          'producer': usageProducerWire(canonical),
          'mapping_ref': mapping.ref,
        },
        'units': facts,
        'provider_amount': amount,
      }),
      telemetryOnly: false,
    );
  }
}
