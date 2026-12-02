/// AgenTools extension identity: the single source of revision constants.
final class ExtensionIdentity {
  const ExtensionIdentity._();

  /// EXT-11: vendor prefix of the revision.
  static const vendorPrefix = 'dev.agentools';

  /// EXT-7: the extension's only data key.
  static const dataKey = '$vendorPrefix/action';

  /// EXT-4: extension identifier of revision `v1`.
  static const identifier = '$vendorPrefix/core';

  /// EXT-5: identifier of the breaking successor.
  static const breakingIdentifier = '$vendorPrefix/core-v2';

  /// EXT-14: spec revision this package implements.
  static const specRevision = 'v1';

  /// EXT-1: extension category per SEP-2133.
  static const category = 'Unofficial per SEP-2133';

  /// EXT-11: `$id` base of the revision's schemas.
  static const schemaIdBase = 'https://agentools.dev/schema/v1/';
}
