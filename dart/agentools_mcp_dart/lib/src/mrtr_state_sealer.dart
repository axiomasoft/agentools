import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:agentools/agentools.dart';

/// AEAD port used to seal and authenticate stateless MRTR `requestState`
/// envelopes without server-side session storage.
abstract interface class StateSealerPort {
  /// Seals [plaintext] bound to [aad] and returns `nonce || ciphertext || tag`.
  Uint8List seal({
    required Uint8List plaintext,
    required Uint8List aad,
    Uint8List? nonce,
  });

  /// Verifies and decrypts [sealed] bound to [aad]. Throws
  /// [MrtrStateSealException] on any authentication or structural failure.
  Uint8List open({required Uint8List sealed, required Uint8List aad});
}

enum MrtrStateFailureKind {
  malformed,
  authenticationFailed,
  expired,
  epochStale,
  schemaDrift,
  contextMismatch,
}

final class MrtrStateSealException implements Exception {
  const MrtrStateSealException(this.kind, this.message);

  final MrtrStateFailureKind kind;
  final String message;

  factory MrtrStateSealException.malformed(String detail) =>
      MrtrStateSealException(MrtrStateFailureKind.malformed, detail);

  factory MrtrStateSealException.authenticationFailed() =>
      const MrtrStateSealException(
        MrtrStateFailureKind.authenticationFailed,
        'AEAD authentication tag verification failed for requestState.',
      );

  factory MrtrStateSealException.expired() => const MrtrStateSealException(
    MrtrStateFailureKind.expired,
    'Stateless MRTR requestState TTL has expired.',
  );

  factory MrtrStateSealException.epochStale(String field) =>
      MrtrStateSealException(
        MrtrStateFailureKind.epochStale,
        'Stateless MRTR requestState $field is stale.',
      );

  factory MrtrStateSealException.schemaDrift() => const MrtrStateSealException(
    MrtrStateFailureKind.schemaDrift,
    'Stateless MRTR requestState schemaPin no longer matches the descriptor.',
  );

  factory MrtrStateSealException.contextMismatch(String field) =>
      MrtrStateSealException(
        MrtrStateFailureKind.contextMismatch,
        'Stateless MRTR requestState $field does not match caller context.',
      );

  @override
  String toString() => 'MrtrStateSealException(${kind.name}): $message';
}

/// Pure-Dart RFC 8439 `AEAD_CHACHA20_POLY1305` implementation of
/// [StateSealerPort] with 256-bit keys, 96-bit nonces, and 128-bit tags.
final class ChaCha20Poly1305StateSealer implements StateSealerPort {
  ChaCha20Poly1305StateSealer(Uint8List key, {Random? random})
    : _key = Uint8List.fromList(key),
      _random = random ?? Random.secure() {
    if (_key.length != keyLength) {
      throw ArgumentError.value(
        key.length,
        'key',
        'ChaCha20-Poly1305 requires a 32-byte key.',
      );
    }
  }

  static const keyLength = 32;
  static const nonceLength = 12;
  static const tagLength = 16;

  static final BigInt _poly1305Prime = (BigInt.one << 130) - BigInt.from(5);
  static final BigInt _mask128 = (BigInt.one << 128) - BigInt.one;

  final Uint8List _key;
  final Random _random;

  @override
  Uint8List seal({
    required Uint8List plaintext,
    required Uint8List aad,
    Uint8List? nonce,
  }) {
    final effectiveNonce = nonce == null
        ? _randomNonce()
        : Uint8List.fromList(nonce);
    if (effectiveNonce.length != nonceLength) {
      throw ArgumentError.value(
        effectiveNonce.length,
        'nonce',
        'ChaCha20-Poly1305 requires a 12-byte nonce.',
      );
    }

    final polyKey = _chacha20Block(_key, 0, effectiveNonce).sublist(0, 32);
    final ciphertext = _chacha20Xor(_key, 1, effectiveNonce, plaintext);
    final tag = _computeTag(polyKey, aad, ciphertext);

    final out = Uint8List(nonceLength + ciphertext.length + tagLength)
      ..setRange(0, nonceLength, effectiveNonce)
      ..setRange(nonceLength, nonceLength + ciphertext.length, ciphertext)
      ..setRange(
        nonceLength + ciphertext.length,
        nonceLength + ciphertext.length + tagLength,
        tag,
      );
    return out;
  }

  @override
  Uint8List open({required Uint8List sealed, required Uint8List aad}) {
    if (sealed.length < nonceLength + tagLength) {
      throw MrtrStateSealException.malformed(
        'Sealed envelope is shorter than nonce + authentication tag.',
      );
    }
    final nonce = sealed.sublist(0, nonceLength);
    final ciphertextEnd = sealed.length - tagLength;
    final ciphertext = sealed.sublist(nonceLength, ciphertextEnd);
    final providedTag = sealed.sublist(ciphertextEnd);

    final polyKey = _chacha20Block(_key, 0, nonce).sublist(0, 32);
    final expectedTag = _computeTag(polyKey, aad, ciphertext);

    if (!_constantTimeEquals(providedTag, expectedTag)) {
      throw MrtrStateSealException.authenticationFailed();
    }
    return _chacha20Xor(_key, 1, nonce, ciphertext);
  }

  Uint8List _randomNonce() {
    final bytes = Uint8List(nonceLength);
    for (var i = 0; i < nonceLength; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  static Uint8List _computeTag(
    Uint8List polyKey,
    Uint8List aad,
    Uint8List ciphertext,
  ) {
    final aadPad = (16 - (aad.length % 16)) % 16;
    final ctPad = (16 - (ciphertext.length % 16)) % 16;
    final macData = Uint8List(
      aad.length + aadPad + ciphertext.length + ctPad + 16,
    );
    var offset = 0;
    macData.setRange(offset, offset + aad.length, aad);
    offset += aad.length + aadPad;
    macData.setRange(offset, offset + ciphertext.length, ciphertext);
    offset += ciphertext.length + ctPad;
    _writeLe64(macData, offset, aad.length);
    _writeLe64(macData, offset + 8, ciphertext.length);
    return _poly1305Mac(polyKey, macData);
  }

  static Uint8List _poly1305Mac(Uint8List oneTimeKey, Uint8List message) {
    final rBytes = Uint8List.fromList(oneTimeKey.sublist(0, 16));
    rBytes[3] &= 15;
    rBytes[7] &= 15;
    rBytes[11] &= 15;
    rBytes[15] &= 15;
    rBytes[4] &= 252;
    rBytes[8] &= 252;
    rBytes[12] &= 252;

    final r = _leBytesToBigInt(rBytes);
    final s = _leBytesToBigInt(oneTimeKey.sublist(16, 32));

    var acc = BigInt.zero;
    for (var offset = 0; offset < message.length; offset += 16) {
      final end = offset + 16 < message.length ? offset + 16 : message.length;
      final chunkLen = end - offset;
      final block =
          _leBytesToBigInt(message.sublist(offset, end)) +
          (BigInt.one << (8 * chunkLen));
      acc = ((acc + block) * r) % _poly1305Prime;
    }

    final finalTag = (acc + s) & _mask128;
    return _bigIntToLeBytes(finalTag, tagLength);
  }

  static Uint8List _chacha20Xor(
    Uint8List key,
    int initialCounter,
    Uint8List nonce,
    Uint8List input,
  ) {
    final output = Uint8List(input.length);
    var counter = initialCounter;
    for (var offset = 0; offset < input.length; offset += 64) {
      final block = _chacha20Block(key, counter, nonce);
      counter = (counter + 1) & 0xffffffff;
      final limit = offset + 64 < input.length ? 64 : input.length - offset;
      for (var i = 0; i < limit; i++) {
        output[offset + i] = input[offset + i] ^ block[i];
      }
    }
    return output;
  }

  static Uint8List _chacha20Block(Uint8List key, int counter, Uint8List nonce) {
    final initial = Uint32List(16);
    initial[0] = 0x61707865;
    initial[1] = 0x3320646e;
    initial[2] = 0x79622d32;
    initial[3] = 0x6b206574;
    for (var i = 0; i < 8; i++) {
      initial[4 + i] = _readLe32(key, i * 4);
    }
    initial[12] = counter & 0xffffffff;
    initial[13] = _readLe32(nonce, 0);
    initial[14] = _readLe32(nonce, 4);
    initial[15] = _readLe32(nonce, 8);

    final working = Uint32List.fromList(initial);
    for (var round = 0; round < 10; round++) {
      _quarterRound(working, 0, 4, 8, 12);
      _quarterRound(working, 1, 5, 9, 13);
      _quarterRound(working, 2, 6, 10, 14);
      _quarterRound(working, 3, 7, 11, 15);
      _quarterRound(working, 0, 5, 10, 15);
      _quarterRound(working, 1, 6, 11, 12);
      _quarterRound(working, 2, 7, 8, 13);
      _quarterRound(working, 3, 4, 9, 14);
    }

    final out = Uint8List(64);
    for (var i = 0; i < 16; i++) {
      _writeLe32(out, i * 4, (working[i] + initial[i]) & 0xffffffff);
    }
    return out;
  }

  static void _quarterRound(Uint32List s, int a, int b, int c, int d) {
    s[a] = (s[a] + s[b]) & 0xffffffff;
    s[d] = _rotl32(s[d] ^ s[a], 16);
    s[c] = (s[c] + s[d]) & 0xffffffff;
    s[b] = _rotl32(s[b] ^ s[c], 12);
    s[a] = (s[a] + s[b]) & 0xffffffff;
    s[d] = _rotl32(s[d] ^ s[a], 8);
    s[c] = (s[c] + s[d]) & 0xffffffff;
    s[b] = _rotl32(s[b] ^ s[c], 7);
  }

  static int _rotl32(int value, int shift) =>
      ((value << shift) | (value >>> (32 - shift))) & 0xffffffff;

  static int _readLe32(Uint8List bytes, int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  static void _writeLe32(Uint8List bytes, int offset, int value) {
    bytes[offset] = value & 0xff;
    bytes[offset + 1] = (value >>> 8) & 0xff;
    bytes[offset + 2] = (value >>> 16) & 0xff;
    bytes[offset + 3] = (value >>> 24) & 0xff;
  }

  static void _writeLe64(Uint8List bytes, int offset, int value) {
    var v = value;
    for (var i = 0; i < 8; i++) {
      bytes[offset + i] = v & 0xff;
      v >>>= 8;
    }
  }

  static BigInt _leBytesToBigInt(Uint8List bytes) {
    var result = BigInt.zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      result = (result << 8) | BigInt.from(bytes[i]);
    }
    return result;
  }

  static Uint8List _bigIntToLeBytes(BigInt value, int length) {
    final out = Uint8List(length);
    var v = value;
    final mask = BigInt.from(0xff);
    for (var i = 0; i < length; i++) {
      out[i] = (v & mask).toInt();
      v >>= 8;
    }
    return out;
  }

  static bool _constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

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
  }) : payload = _deepFreezeMap(payload) {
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
///
/// Epoch bindings ([expectedPolicyEpoch], [expectedEngagementEpoch]),
/// [expectedPersona], [expectedSchemaPin], and [expectedArgumentsFingerprint]
/// are mandatory so stale policy, engagement, persona, descriptor, or
/// modified-argument states can never be silently accepted while a TTL is
/// still active.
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

/// Seals and verifies stateless `input_required` (`McpToolOutcomeKind.inputRequired`)
/// MRTR pause state using RFC 8785 JCS canonicalization and AEAD bound to
/// `AAD = "$tenantId:$principalId:$toolName:$descriptorDigest"`.
final class MrtrStateSealer {
  MrtrStateSealer({required this._sealer, Canonicalizer? canonicalizer})
    : _canonicalizer = canonicalizer ?? Canonicalizer();

  factory MrtrStateSealer.withKey(
    Uint8List key, {
    Canonicalizer? canonicalizer,
    Random? random,
  }) => MrtrStateSealer(
    sealer: ChaCha20Poly1305StateSealer(key, random: random),
    canonicalizer: canonicalizer,
  );

  static const envelopePrefix = 'mrtr1.';

  final StateSealerPort _sealer;
  final Canonicalizer _canonicalizer;

  static Uint8List buildAad({
    required String tenantId,
    required String principalId,
    required String toolName,
    required String descriptorDigest,
  }) => Uint8List.fromList(
    utf8.encode('$tenantId:$principalId:$toolName:$descriptorDigest'),
  );

  String seal(MrtrPendingState state, {Uint8List? nonce}) {
    final canonical = _canonicalizer.canonicalize(state.toJson());
    final aad = buildAad(
      tenantId: state.tenantId,
      principalId: state.principalId,
      toolName: state.toolName,
      descriptorDigest: state.descriptorDigest,
    );
    final sealed = _sealer.seal(
      plaintext: Uint8List.fromList(utf8.encode(canonical)),
      aad: aad,
      nonce: nonce,
    );
    return '$envelopePrefix${base64Url.encode(sealed).replaceAll('=', '')}';
  }

  MrtrPendingState unseal(
    String requestState, {
    required MrtrStateContext context,
    required DateTime now,
  }) {
    if (!requestState.startsWith(envelopePrefix)) {
      throw MrtrStateSealException.malformed(
        'requestState does not start with $envelopePrefix.',
      );
    }
    final encoded = requestState.substring(envelopePrefix.length);
    if (encoded.isEmpty) {
      throw MrtrStateSealException.malformed('requestState payload is empty.');
    }
    final Uint8List raw;
    try {
      final padded = encoded + ('=' * ((4 - encoded.length % 4) % 4));
      raw = Uint8List.fromList(base64Url.decode(padded));
    } on FormatException {
      throw MrtrStateSealException.malformed(
        'requestState is not valid base64url.',
      );
    }

    final aad = buildAad(
      tenantId: context.tenantId,
      principalId: context.principalId,
      toolName: context.toolName,
      descriptorDigest: context.descriptorDigest,
    );
    final plaintext = _sealer.open(sealed: raw, aad: aad);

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
}

Map<String, Object?> _deepFreezeMap(Map<Object?, Object?> map) =>
    Map<String, Object?>.unmodifiable({
      for (final entry in map.entries)
        entry.key.toString(): _deepFreezeValue(entry.value),
    });

Object? _deepFreezeValue(Object? value) {
  if (value is Map) {
    return _deepFreezeMap(value);
  }
  if (value is List) {
    return List<Object?>.unmodifiable(value.map(_deepFreezeValue));
  }
  return value;
}
