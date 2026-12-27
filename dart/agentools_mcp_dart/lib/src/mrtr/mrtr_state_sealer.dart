import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:agentools/agentools.dart';

import '../internal/collections.dart';
import 'chacha20_poly1305.dart';

/// Pending MRTR (`input_required`) pause state carried inside a sealed
/// stateless `requestState` envelope.
final class MrtrPendingState {
  MrtrPendingState({
    required this.tenantId,
    required this.principalId,
    required this.toolName,
    required this.descriptorDigest,
    required this.policyEpoch,
    required this.engagementEpoch,
    required this.persona,
    required this.schemaPin,
    required this.argumentsFingerprint,
    required this.issuedAt,
    required this.expiresAt,
    Map<String, Object?> payload = const {},
  }) : payload = deepFreezeMap(payload) {
    if (tenantId.isEmpty ||
        principalId.isEmpty ||
        toolName.isEmpty ||
        descriptorDigest.isEmpty ||
        persona.isEmpty ||
        schemaPin.isEmpty ||
        argumentsFingerprint.isEmpty) {
      throw ArgumentError('All MRTR binding fields must be non-empty.');
    }
    if (!expiresAt.isAfter(issuedAt)) {
      throw ArgumentError('MRTR expiresAt must be after issuedAt.');
    }
  }

  final String tenantId;
  final String principalId;
  final String toolName;
  final String descriptorDigest;
  final int policyEpoch;
  final int engagementEpoch;
  final String persona;
  final String schemaPin;
  final String argumentsFingerprint;
  final DateTime issuedAt;
  final DateTime expiresAt;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => {
    'v': 1,
    'tenantId': tenantId,
    'principalId': principalId,
    'toolName': toolName,
    'descriptorDigest': descriptorDigest,
    'policyEpoch': policyEpoch,
    'engagementEpoch': engagementEpoch,
    'persona': persona,
    'schemaPin': schemaPin,
    'argumentsFingerprint': argumentsFingerprint,
    'issuedAt': issuedAt.toUtc().toIso8601String(),
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'payload': payload,
  };

  factory MrtrPendingState.fromJson(Map<String, Object?> map) {
    if (map['v'] != 1) {
      throw MrtrStateSealException.malformed(
        'Unsupported MRTR state version: ${map['v']}.',
      );
    }

    String requireString(String key) {
      final value = map[key];
      if (value is! String || value.isEmpty) {
        throw MrtrStateSealException.malformed('Missing or invalid $key.');
      }
      return value;
    }

    int requireInt(String key) {
      final value = map[key];
      if (value is! int) {
        throw MrtrStateSealException.malformed('Missing or invalid $key.');
      }
      return value;
    }

    final rawPayload = map['payload'];
    if (rawPayload is! Map) {
      throw MrtrStateSealException.malformed('Missing or invalid payload.');
    }

    final issuedAt = DateTime.tryParse(requireString('issuedAt'));
    final expiresAt = DateTime.tryParse(requireString('expiresAt'));
    if (issuedAt == null || expiresAt == null || !expiresAt.isAfter(issuedAt)) {
      throw MrtrStateSealException.malformed('Invalid MRTR timestamps.');
    }

    return MrtrPendingState(
      tenantId: requireString('tenantId'),
      principalId: requireString('principalId'),
      toolName: requireString('toolName'),
      descriptorDigest: requireString('descriptorDigest'),
      policyEpoch: requireInt('policyEpoch'),
      engagementEpoch: requireInt('engagementEpoch'),
      persona: requireString('persona'),
      schemaPin: requireString('schemaPin'),
      argumentsFingerprint: requireString('argumentsFingerprint'),
      issuedAt: issuedAt.toUtc(),
      expiresAt: expiresAt.toUtc(),
      payload: Map<String, Object?>.from(rawPayload),
    );
  }
}

/// Caller context verified when unsealing a stateless MRTR `requestState`.
final class MrtrStateContext {
  const MrtrStateContext({
    required this.tenantId,
    required this.principalId,
    required this.toolName,
    required this.descriptorDigest,
    required this.expectedPolicyEpoch,
    required this.expectedEngagementEpoch,
    required this.expectedPersona,
    required this.expectedSchemaPin,
    required this.expectedArgumentsFingerprint,
  });

  final String tenantId;
  final String principalId;
  final String toolName;
  final String descriptorDigest;
  final int expectedPolicyEpoch;
  final int expectedEngagementEpoch;
  final String expectedPersona;
  final String expectedSchemaPin;
  final String expectedArgumentsFingerprint;
}

/// Seals and verifies stateless `input_required` MRTR pause state using
/// RFC 8785 JCS canonicalization and AEAD bound to injective length-prefixed
/// AAD. Optionally supports key rotation via [keyring] and [activeKeyId]
/// (`mrtr2.<kid>.<b64>`).
final class MrtrStateSealer {
  MrtrStateSealer({
    required StateSealerPort sealer,
    Canonicalizer? canonicalizer,
    this.maxSealedBytes = ChaCha20Poly1305StateSealer.maxSealedBytes,
    this.activeKeyId,
    Map<String, StateSealerPort>? keyring,
  }) : // ignore: prefer_initializing_formals
       _sealer = sealer,
       _canonicalizer = canonicalizer ?? Canonicalizer(),
       _keyring = keyring == null ? const {} : Map.unmodifiable(keyring) {
    if (maxSealedBytes <
        ChaCha20Poly1305StateSealer.nonceLength +
            ChaCha20Poly1305StateSealer.tagLength) {
      throw ArgumentError.value(
        maxSealedBytes,
        'maxSealedBytes',
        'must fit at least nonce + tag',
      );
    }
    if (activeKeyId != null &&
        (!_keyIdPattern.hasMatch(activeKeyId!) ||
            !_keyring.containsKey(activeKeyId))) {
      throw ArgumentError.value(
        activeKeyId,
        'activeKeyId',
        'must match ^[A-Za-z0-9_-]{1,64}\$ and exist in keyring',
      );
    }
  }

  factory MrtrStateSealer.withKey(
    Uint8List key, {
    Canonicalizer? canonicalizer,
    Random? random,
    int maxSealedBytes = ChaCha20Poly1305StateSealer.maxSealedBytes,
  }) => MrtrStateSealer(
    sealer: ChaCha20Poly1305StateSealer(key, random: random),
    canonicalizer: canonicalizer,
    maxSealedBytes: maxSealedBytes,
  );

  static const envelopePrefix = 'mrtr1.';
  static const versionedEnvelopePrefix = 'mrtr2.';
  static final _keyIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
  static final _base64UrlPattern = RegExp(r'^[A-Za-z0-9_-]+$');

  final StateSealerPort _sealer;
  final Canonicalizer _canonicalizer;
  final int maxSealedBytes;
  final String? activeKeyId;
  final Map<String, StateSealerPort> _keyring;

  /// Builds injective length-prefixed AAD so delimiters inside identifiers
  /// cannot collide across distinct tuples.
  static Uint8List buildAad({
    required String tenantId,
    required String principalId,
    required String toolName,
    required String descriptorDigest,
  }) {
    final buf = StringBuffer('mrtr-aad-v2:');
    for (final part in [tenantId, principalId, toolName, descriptorDigest]) {
      final bytes = utf8.encode(part);
      buf.write('${bytes.length}:$part,');
    }
    return Uint8List.fromList(utf8.encode(buf.toString()));
  }

  String seal(MrtrPendingState state, {Uint8List? nonce}) {
    final canonical = _canonicalizer.canonicalize(state.toJson());
    final plaintext = Uint8List.fromList(utf8.encode(canonical));
    if (plaintext.length +
            ChaCha20Poly1305StateSealer.nonceLength +
            ChaCha20Poly1305StateSealer.tagLength >
        maxSealedBytes) {
      throw MrtrStateSealException.malformed(
        'MRTR state exceeds maxSealedBytes ($maxSealedBytes).',
      );
    }
    final aad = buildAad(
      tenantId: state.tenantId,
      principalId: state.principalId,
      toolName: state.toolName,
      descriptorDigest: state.descriptorDigest,
    );
    final kid = activeKeyId;
    final sealer = kid == null ? _sealer : _keyring[kid]!;
    final sealed = sealer.seal(plaintext: plaintext, aad: aad, nonce: nonce);
    final encoded = _encodeBase64Url(sealed);
    if (kid != null) {
      return '$versionedEnvelopePrefix$kid.$encoded';
    }
    return '$envelopePrefix$encoded';
  }

  MrtrPendingState unseal(
    String requestState, {
    required MrtrStateContext context,
    required DateTime now,
  }) {
    final StateSealerPort sealer;
    final String encoded;
    if (requestState.startsWith(versionedEnvelopePrefix)) {
      final rest = requestState.substring(versionedEnvelopePrefix.length);
      final dot = rest.indexOf('.');
      if (dot <= 0) {
        throw MrtrStateSealException.malformed(
          'mrtr2 requestState is missing key id separator.',
        );
      }
      final kid = rest.substring(0, dot);
      final candidate = _keyring[kid];
      if (!_keyIdPattern.hasMatch(kid) || candidate == null) {
        throw MrtrStateSealException.authenticationFailed();
      }
      sealer = candidate;
      encoded = rest.substring(dot + 1);
    } else if (requestState.startsWith(envelopePrefix)) {
      sealer = _sealer;
      encoded = requestState.substring(envelopePrefix.length);
    } else {
      throw MrtrStateSealException.malformed(
        'requestState does not start with $envelopePrefix or $versionedEnvelopePrefix.',
      );
    }

    final raw = _decodeCanonicalBase64Url(encoded);
    if (raw.length > maxSealedBytes) {
      throw MrtrStateSealException.malformed(
        'Sealed MRTR requestState exceeds maxSealedBytes ($maxSealedBytes).',
      );
    }

    final aad = buildAad(
      tenantId: context.tenantId,
      principalId: context.principalId,
      toolName: context.toolName,
      descriptorDigest: context.descriptorDigest,
    );
    final plaintext = sealer.open(sealed: raw, aad: aad);

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(plaintext));
    } on FormatException {
      throw MrtrStateSealException.malformed(
        'Decrypted requestState is not valid UTF-8 JSON.',
      );
    }
    if (decoded is! Map) {
      throw MrtrStateSealException.malformed(
        'Decrypted requestState must be a JSON object.',
      );
    }
    final state = MrtrPendingState.fromJson(Map<String, Object?>.from(decoded));

    if (!state.expiresAt.isAfter(now)) {
      throw MrtrStateSealException.expired();
    }
    if (state.tenantId != context.tenantId) {
      throw MrtrStateSealException.contextMismatch('tenantId');
    }
    if (state.principalId != context.principalId) {
      throw MrtrStateSealException.contextMismatch('principalId');
    }
    if (state.toolName != context.toolName) {
      throw MrtrStateSealException.contextMismatch('toolName');
    }
    if (state.descriptorDigest != context.descriptorDigest) {
      throw MrtrStateSealException.contextMismatch('descriptorDigest');
    }
    if (state.policyEpoch != context.expectedPolicyEpoch) {
      throw MrtrStateSealException.epochStale('policyEpoch');
    }
    if (state.engagementEpoch != context.expectedEngagementEpoch) {
      throw MrtrStateSealException.epochStale('engagementEpoch');
    }
    if (context.expectedPersona.isEmpty ||
        state.persona != context.expectedPersona) {
      throw MrtrStateSealException.contextMismatch('persona');
    }
    if (context.expectedSchemaPin.isEmpty ||
        state.schemaPin != context.expectedSchemaPin) {
      throw MrtrStateSealException.schemaDrift();
    }
    if (context.expectedArgumentsFingerprint.isEmpty ||
        state.argumentsFingerprint != context.expectedArgumentsFingerprint) {
      throw MrtrStateSealException.contextMismatch('argumentsFingerprint');
    }
    return state;
  }

  static String _encodeBase64Url(Uint8List bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _decodeCanonicalBase64Url(String encoded) {
    if (encoded.isEmpty ||
        encoded.length % 4 == 1 ||
        !_base64UrlPattern.hasMatch(encoded)) {
      throw MrtrStateSealException.malformed(
        'requestState is not canonical unpadded base64url.',
      );
    }
    final padded = encoded + ('=' * ((4 - encoded.length % 4) % 4));
    try {
      final decoded = Uint8List.fromList(base64Url.decode(padded));
      if (_encodeBase64Url(decoded) != encoded) {
        throw MrtrStateSealException.malformed(
          'requestState base64url contains non-canonical trailing bits.',
        );
      }
      return decoded;
    } on FormatException {
      throw MrtrStateSealException.malformed(
        'requestState is not valid base64url.',
      );
    }
  }
}
