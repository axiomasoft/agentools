/// Deep-freezes a JSON-compatible map recursively.
Map<String, Object?> deepFreezeMap(Map<Object?, Object?> map) =>
    Map<String, Object?>.unmodifiable({
      for (final entry in map.entries)
        entry.key.toString(): deepFreezeValue(entry.value),
    });

/// Deep-freezes a JSON-compatible value recursively.
Object? deepFreezeValue(Object? value) {
  if (value is Map) {
    return deepFreezeMap(value);
  }
  if (value is List) {
    return List<Object?>.unmodifiable(value.map(deepFreezeValue));
  }
  return value;
}

/// Compares two strings by UTF-16 code units (RFC 8785 key ordering).
int compareUtf16(String left, String right) {
  final leftUnits = left.codeUnits;
  final rightUnits = right.codeUnits;
  final limit = leftUnits.length < rightUnits.length
      ? leftUnits.length
      : rightUnits.length;
  for (var i = 0; i < limit; i++) {
    final diff = leftUnits[i] - rightUnits[i];
    if (diff != 0) return diff;
  }
  return leftUnits.length - rightUnits.length;
}

/// Constant-time byte slice equality check.
bool constantTimeEquals(List<int> left, List<int> right) {
  final maxLen = left.length > right.length ? left.length : right.length;
  var diff = left.length ^ right.length;
  for (var i = 0; i < maxLen; i++) {
    final a = i < left.length ? left[i] : 0;
    final b = i < right.length ? right[i] : 0;
    diff |= a ^ b;
  }
  return diff == 0;
}
