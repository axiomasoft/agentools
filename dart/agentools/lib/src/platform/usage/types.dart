enum UsageProducer { transport, sdkHook }

/// Wire status of a usage admission decision.
enum UsageAdmissionStatus {
  admitted('admitted'),
  denied('denied'),
  unavailable('unavailable'),
  unknown('unknown'),
  notFound('not_found');

  const UsageAdmissionStatus(this.wireValue);
  final String wireValue;

  static UsageAdmissionStatus parse(String value) {
    for (final status in values) {
      if (status.wireValue == value) return status;
    }
    throw ArgumentError('Unknown admission status');
  }
}

/// How a mapping treats cache-write tokens relative to uncached input.
enum UsageCacheWriteRelation {
  subsetOfUncached('subset_of_uncached'),
  separate('separate');

  const UsageCacheWriteRelation(this.wireValue);
  final String wireValue;

  static UsageCacheWriteRelation parse(String value) {
    for (final relation in values) {
      if (relation.wireValue == value) return relation;
    }
    throw ArgumentError('Explicit overlap required');
  }
}

/// How a mapping treats reasoning tokens relative to output tokens.
enum UsageReasoningRelation {
  subsetOfOutput('subset_of_output'),
  separate('separate');

  const UsageReasoningRelation(this.wireValue);
  final String wireValue;

  static UsageReasoningRelation parse(String value) {
    for (final relation in values) {
      if (relation.wireValue == value) return relation;
    }
    throw ArgumentError('Explicit overlap required');
  }
}

String usageProducerWire(UsageProducer producer) =>
    producer == UsageProducer.transport ? 'transport' : 'sdk_hook';
