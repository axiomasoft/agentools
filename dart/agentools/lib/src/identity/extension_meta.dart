import 'extension_identity.dart';
import 'vendor_meta_key.dart';

/// Reads profile data from `_meta` without rejecting extra keys (EXT-10, §J9).
final class ExtensionMeta {
  const ExtensionMeta._();

  /// EXT-7, EXT-10: reads only the declared data key.
  static Map<String, Object?>? actionData(Map<String, Object?> meta) {
    final data = meta[ExtensionIdentity.dataKey];
    if (data is! Map) {
      return null;
    }

    final actionData = <String, Object?>{};
    for (final entry in data.entries) {
      if (entry.key is! String) {
        return null;
      }
      actionData[entry.key as String] = entry.value;
    }

    return actionData;
  }

  /// Structural half of must-ignore: an extra top-level key does not reject the document.
  static bool acceptsTopLevelDocument(Map<String, Object?> document) => true;

  /// An unknown key under our prefix is ignored, not rejected.
  static Iterable<String> ignorableOwnVendorKeys(Map<String, Object?> meta) {
    return meta.keys.where(
      (key) =>
          key != ExtensionIdentity.dataKey &&
          VendorMetaKey.isOwnVendorPrefix(key),
    );
  }
}
