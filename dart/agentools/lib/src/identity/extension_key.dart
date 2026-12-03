import 'extension_identity.dart';
import 'extension_key_parse.dart';

/// Pure parse of the key a producer names as its AgenTools data key.
final class ExtensionKey {
  const ExtensionKey._(this.value);

  final String value;

  /// EXT-7: the only declared data key.
  static ExtensionKey action() => ExtensionKey._(ExtensionIdentity.dataKey);

  /// Parses a key the producer claims as its own.
  static ExtensionKeyParse parseOwn(String key) {
    if (!key.startsWith('${ExtensionIdentity.vendorPrefix}/')) {
      return ForeignVendorKeyReject(
        '$key does not use the ${ExtensionIdentity.vendorPrefix} vendor prefix.',
      );
    }
    if (RegExp(r'(?:-v[0-9]+|/v[0-9]+)$').hasMatch(key)) {
      return VersionedDataKeyReject(
        '$key puts a version in the extension data key.',
      );
    }
    final ownKeyPattern = RegExp(
      r'^dev\.agentools/(?:[A-Za-z0-9]|[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9])$',
    );
    if (!ownKeyPattern.hasMatch(key)) {
      return InvalidVendorKeyReject(
        '$key does not match the AgenTools vendor-key grammar.',
      );
    }
    if (key != ExtensionIdentity.dataKey) {
      return InvalidVendorKeyReject(
        '$key is not the declared AgenTools data key.',
      );
    }

    return ExtensionKeyParsed(ExtensionKey._(key));
  }
}
