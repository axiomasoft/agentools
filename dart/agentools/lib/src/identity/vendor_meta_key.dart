import 'extension_identity.dart';

/// Outcome of checking one of this revision's own `_meta` keys (EXT-8).
sealed class VendorMetaKeyParse {
  const VendorMetaKeyParse();
}

final class VendorMetaKeyAccepted extends VendorMetaKeyParse {
  const VendorMetaKeyAccepted(this.key);

  final String key;
}

final class VendorMetaKeyRejected extends VendorMetaKeyParse {
  const VendorMetaKeyRejected(this.message);

  final String message;
}

/// Grammar of this revision's own `_meta` keys under the `dev.agentools/` prefix.
final class VendorMetaKey {
  const VendorMetaKey._();

  static final RegExp _ownMetaKeyPattern = RegExp(
    r'^dev\.agentools/(?:[A-Za-z0-9]|[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9])$',
  );

  static final RegExp _reservedMcpPrefixPattern = RegExp(
    r'^[A-Za-z][A-Za-z0-9-]*\.(?:modelcontextprotocol|mcp)(?:[./])',
  );

  /// EXT-8: checks the grammar of one of our own `_meta` keys.
  static VendorMetaKeyParse parseOwn(String key) {
    if (_reservedMcpPrefixPattern.hasMatch(key)) {
      return VendorMetaKeyRejected('$key uses a reserved MCP vendor prefix.');
    }
    if (!key.startsWith('${ExtensionIdentity.vendorPrefix}/')) {
      return VendorMetaKeyRejected(
        '$key does not use the ${ExtensionIdentity.vendorPrefix} vendor prefix.',
      );
    }
    if (RegExp(r'(?:-v[0-9]+|/v[0-9]+)$').hasMatch(key)) {
      return VendorMetaKeyRejected(
        '$key puts a version in the vendor meta key.',
      );
    }
    if (!_ownMetaKeyPattern.hasMatch(key)) {
      return VendorMetaKeyRejected(
        '$key does not match the AgenTools vendor-key grammar.',
      );
    }

    return VendorMetaKeyAccepted(key);
  }

  /// An unknown key under our prefix is not a document parse error.
  static bool isOwnVendorPrefix(String key) =>
      key.startsWith('${ExtensionIdentity.vendorPrefix}/');
}
