import 'dart:convert';

import '../../schema/canonicalizer.dart';
import 'event.dart';

final class UsageConflict implements Exception {
  const UsageConflict();
  @override
  String toString() => 'USAGE_PAYLOAD_CONFLICT';
}

final class UsageProjection {
  final List<UsageEvent> history;
  final Map<String, UsageEvent> active;

  UsageProjection(List<UsageEvent> history, Map<String, UsageEvent> active)
    : history = List.unmodifiable(history),
      active = Map.unmodifiable(active);
}

final class UsageFold {
  static UsageProjection fold(List<UsageEvent> input) {
    final events = List<UsageEvent>.of(input)
      ..sort((a, b) {
        final order = a.operation.compareTo(b.operation);
        return order == 0 ? a.version.compareTo(b.version) : order;
      });
    final identities = <String, String>{};
    final ids = <String, String>{};
    final active = <String, UsageEvent>{};
    final history = <UsageEvent>[];
    final canonicalizer = Canonicalizer();
    for (final event in events) {
      final identity = jsonEncode([event.operation, event.version]);
      final id = jsonEncode([event.tenant, event.eventId]);
      if ((identities.containsKey(identity) &&
              identities[identity] != event.hash) ||
          (ids.containsKey(id) && ids[id] != event.hash)) {
        throw const UsageConflict();
      }
      if (identities.containsKey(identity)) continue;
      final before = active[event.operation];
      final supersedes = event.toJson()['supersedes_event_id'];
      if (before == null
          ? supersedes != null
          : supersedes != before.eventId || event.version <= before.version) {
        throw ArgumentError('Missing predecessor or correction branch');
      }
      if (before != null &&
          canonicalizer.canonicalize(before.binding()) !=
              canonicalizer.canonicalize(event.binding())) {
        throw const UsageConflict();
      }
      identities[identity] = event.hash;
      ids[id] = event.hash;
      active[event.operation] = event;
      history.add(event);
    }
    return UsageProjection(history, active);
  }
}
