import 'extension_identity.dart';

/// Extension announcement read from the `capabilities.extensions` map.
final class ExtensionAnnouncement {
  const ExtensionAnnouncement(this.specRevision);

  final String? specRevision;

  /// EXT-13, EXT-14: local announcement of the current revision.
  static Map<String, Map<String, String>> local() => {
    ExtensionIdentity.identifier: {
      'specRevision': ExtensionIdentity.specRevision,
    },
  };

  /// EXT-14: an unknown or incomplete entry counts as an unknown revision.
  static ExtensionAnnouncement fromExtensions(Map<String, Object?> extensions) {
    final settings = extensions[ExtensionIdentity.identifier];
    if (settings is! Map) {
      return const ExtensionAnnouncement(null);
    }
    final specRevision = settings['specRevision'];
    if (specRevision is! String) {
      return const ExtensionAnnouncement(null);
    }

    return ExtensionAnnouncement(specRevision);
  }

  /// EXT-14: support is announced only when the revision matches.
  bool supportsCurrentRevision() =>
      specRevision == ExtensionIdentity.specRevision;
}
