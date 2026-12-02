import 'extension_key.dart';

/// Result of parsing the key a producer names as its AgenTools data key.
sealed class ExtensionKeyParse {
  const ExtensionKeyParse();
}

/// Successful parse of the declared data key.
final class ExtensionKeyParsed extends ExtensionKeyParse {
  const ExtensionKeyParsed(this.key);

  final ExtensionKey key;
}

/// Parse rejection with a named diagnostic.
sealed class ExtensionKeyReject extends ExtensionKeyParse {
  const ExtensionKeyReject(this.message);

  final String message;
}

/// EXT-10: key with another vendor's prefix.
final class ForeignVendorKeyReject extends ExtensionKeyReject {
  const ForeignVendorKeyReject(super.message);
}

/// EXT-6: version embedded in the data key name.
final class VersionedDataKeyReject extends ExtensionKeyReject {
  const VersionedDataKeyReject(super.message);
}

/// EXT-8 / EXT-7: our prefix, but the grammar or key name is wrong.
final class InvalidVendorKeyReject extends ExtensionKeyReject {
  const InvalidVendorKeyReject(super.message);
}
