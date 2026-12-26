import 'dart:convert';

/// Constant-time byte comparison to avoid timing side channels on digests/MACs.
bool constantTimeEquals(List<int> left, List<int> right) {
  final maxLength = left.length > right.length ? left.length : right.length;
  var diff = left.length ^ right.length;
  for (var i = 0; i < maxLength; i++) {
    final a = i < left.length ? left[i] : 0;
    final b = i < right.length ? right[i] : 0;
    diff |= a ^ b;
  }
  return diff == 0;
}

/// Constant-time UTF-8 string comparison for tokens and cryptographic digests.
bool constantTimeStringEquals(String left, String right) =>
    constantTimeEquals(utf8.encode(left), utf8.encode(right));
