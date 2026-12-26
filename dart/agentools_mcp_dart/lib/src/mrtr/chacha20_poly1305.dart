import 'dart:math';
import 'dart:typed_data';

import '../internal/collections.dart';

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
/// [StateSealerPort] with 256-bit keys, 96-bit nonces, 128-bit tags, and a
/// constant-time 5-limb radix-2^26 Poly1305 authenticator.
final class ChaCha20Poly1305StateSealer implements StateSealerPort {
  ChaCha20Poly1305StateSealer(Uint8List key, {Random? random})
    : _key = Uint8List.fromList(key),
      _random = random ?? Random.secure() {
    if (_key.length != keyLength) {
      _key.fillRange(0, _key.length, 0);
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

  /// Upper bound on plaintext/sealed size for stateless MRTR envelopes (64 KiB).
  static const maxSealedBytes = 65536;

  /// Maximum ChaCha20 payload length before the 32-bit block counter (starting
  /// at 1) would wrap into the Poly1305 one-time key block (counter 0).
  static const _maxBlockBytes = 0xfffffffe * 64;

  final Uint8List _key;
  final Random _random;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// Zeroizes the key material held in memory.
  void dispose() {
    if (!_disposed) {
      _key.fillRange(0, _key.length, 0);
      _disposed = true;
    }
  }

  void _assertActive() {
    if (_disposed) {
      throw StateError('ChaCha20Poly1305StateSealer has been disposed.');
    }
  }

  @override
  Uint8List seal({
    required Uint8List plaintext,
    required Uint8List aad,
    Uint8List? nonce,
  }) {
    _assertActive();
    if (plaintext.length > _maxBlockBytes) {
      throw ArgumentError('ChaCha20 plaintext exceeds safe counter range.');
    }
    final effectiveNonce = nonce == null
        ? _randomNonce()
        : Uint8List.fromList(nonce);
    if (effectiveNonce.length != nonceLength) {
      effectiveNonce.fillRange(0, effectiveNonce.length, 0);
      throw ArgumentError.value(
        nonce?.length,
        'nonce',
        'ChaCha20-Poly1305 requires a 12-byte nonce.',
      );
    }

    final polyKeyBlock = _chacha20Block(_key, 0, effectiveNonce);
    final polyKey = Uint8List.fromList(polyKeyBlock.sublist(0, 32));
    try {
      final ciphertext = _chacha20Xor(_key, 1, effectiveNonce, plaintext);
      final tag = _computeTag(polyKey, aad, ciphertext);

      return Uint8List(nonceLength + ciphertext.length + tagLength)
        ..setRange(0, nonceLength, effectiveNonce)
        ..setRange(nonceLength, nonceLength + ciphertext.length, ciphertext)
        ..setRange(
          nonceLength + ciphertext.length,
          nonceLength + ciphertext.length + tagLength,
          tag,
        );
    } finally {
      polyKeyBlock.fillRange(0, polyKeyBlock.length, 0);
      polyKey.fillRange(0, polyKey.length, 0);
    }
  }

  @override
  Uint8List open({required Uint8List sealed, required Uint8List aad}) {
    _assertActive();
    if (sealed.length < nonceLength + tagLength) {
      throw MrtrStateSealException.malformed(
        'Sealed envelope is shorter than nonce + authentication tag.',
      );
    }
    final ciphertextLen = sealed.length - nonceLength - tagLength;
    if (ciphertextLen > _maxBlockBytes) {
      throw MrtrStateSealException.malformed(
        'Sealed envelope exceeds ChaCha20 block counter range.',
      );
    }
    final nonce = sealed.sublist(0, nonceLength);
    final ciphertextEnd = sealed.length - tagLength;
    final ciphertext = sealed.sublist(nonceLength, ciphertextEnd);
    final providedTag = sealed.sublist(ciphertextEnd);

    final polyKeyBlock = _chacha20Block(_key, 0, nonce);
    final polyKey = Uint8List.fromList(polyKeyBlock.sublist(0, 32));
    try {
      final expectedTag = _computeTag(polyKey, aad, ciphertext);
      if (!constantTimeEquals(providedTag, expectedTag)) {
        throw MrtrStateSealException.authenticationFailed();
      }
      return _chacha20Xor(_key, 1, nonce, ciphertext);
    } finally {
      polyKeyBlock.fillRange(0, polyKeyBlock.length, 0);
      polyKey.fillRange(0, polyKey.length, 0);
    }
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
    return poly1305Mac(polyKey, macData);
  }

  /// Constant-time Poly1305 MAC (RFC 8439 §2.5) using 5-limb radix-2^26
  /// arithmetic (Donna-style, branchless final reduction mod 2^130 - 5).
  static Uint8List poly1305Mac(Uint8List oneTimeKey, Uint8List message) {
    final t0 = _readLe32(oneTimeKey, 0);
    final t1 = _readLe32(oneTimeKey, 4);
    final t2 = _readLe32(oneTimeKey, 8);
    final t3 = _readLe32(oneTimeKey, 12);

    // Clamped r in radix 2^26.
    final r0 = t0 & 0x3ffffff;
    final r1 = ((t0 >>> 26) | (t1 << 6)) & 0x3ffff03;
    final r2 = ((t1 >>> 20) | (t2 << 12)) & 0x3ffc0ff;
    final r3 = ((t2 >>> 14) | (t3 << 18)) & 0x3f03fff;
    final r4 = (t3 >>> 8) & 0x00fffff;

    final s1 = r1 * 5;
    final s2 = r2 * 5;
    final s3 = r3 * 5;
    final s4 = r4 * 5;

    var h0 = 0;
    var h1 = 0;
    var h2 = 0;
    var h3 = 0;
    var h4 = 0;

    final block = Uint8List(16);
    for (var offset = 0; offset < message.length; offset += 16) {
      final remaining = message.length - offset;
      final isFull = remaining >= 16;
      final chunkLen = isFull ? 16 : remaining;
      block.fillRange(0, 16, 0);
      block.setRange(0, chunkLen, message, offset);

      final m0 = _readLe32(block, 0);
      final m1 = _readLe32(block, 4);
      final m2 = _readLe32(block, 8);
      final m3 = _readLe32(block, 12);

      h0 += m0 & 0x3ffffff;
      h1 += ((m0 >>> 26) | (m1 << 6)) & 0x3ffffff;
      h2 += ((m1 >>> 20) | (m2 << 12)) & 0x3ffffff;
      h3 += ((m2 >>> 14) | (m3 << 18)) & 0x3ffffff;
      h4 += m3 >>> 8;

      if (isFull) {
        h4 += 1 << 24;
      } else {
        // Add the 0x01 terminator byte at position chunkLen (little-endian).
        final bitPos = chunkLen * 8;
        final limb = bitPos ~/ 26;
        final shift = bitPos % 26;
        final hibit = 1 << shift;
        if (limb == 0) {
          h0 += hibit;
        } else if (limb == 1) {
          h1 += hibit;
        } else if (limb == 2) {
          h2 += hibit;
        } else if (limb == 3) {
          h3 += hibit;
        } else {
          h4 += hibit;
        }
      }

      final d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
      var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
      var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
      var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
      var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;

      var c = d0 >>> 26;
      h0 = d0 & 0x3ffffff;
      d1 += c;
      c = d1 >>> 26;
      h1 = d1 & 0x3ffffff;
      d2 += c;
      c = d2 >>> 26;
      h2 = d2 & 0x3ffffff;
      d3 += c;
      c = d3 >>> 26;
      h3 = d3 & 0x3ffffff;
      d4 += c;
      c = d4 >>> 26;
      h4 = d4 & 0x3ffffff;
      h0 += c * 5;
      c = h0 >>> 26;
      h0 &= 0x3ffffff;
      h1 += c;
    }

    // Final carry propagation.
    var c = h1 >>> 26;
    h1 &= 0x3ffffff;
    h2 += c;
    c = h2 >>> 26;
    h2 &= 0x3ffffff;
    h3 += c;
    c = h3 >>> 26;
    h3 &= 0x3ffffff;
    h4 += c;
    c = h4 >>> 26;
    h4 &= 0x3ffffff;
    h0 += c * 5;
    c = h0 >>> 26;
    h0 &= 0x3ffffff;
    h1 += c;

    // Compute h + (-p) = h + 5 - 2^130.
    var g0 = h0 + 5;
    c = g0 >>> 26;
    g0 &= 0x3ffffff;
    var g1 = h1 + c;
    c = g1 >>> 26;
    g1 &= 0x3ffffff;
    var g2 = h2 + c;
    c = g2 >>> 26;
    g2 &= 0x3ffffff;
    var g3 = h3 + c;
    c = g3 >>> 26;
    g3 &= 0x3ffffff;
    var g4 = h4 + c - (1 << 26);

    // Branchless select: mask = -1 if h >= p (g4 >= 0), else 0.
    var mask = (g4 >>> 63) - 1;
    g0 &= mask;
    g1 &= mask;
    g2 &= mask;
    g3 &= mask;
    g4 &= mask;
    mask = ~mask;
    h0 = (h0 & mask) | g0;
    h1 = (h1 & mask) | g1;
    h2 = (h2 & mask) | g2;
    h3 = (h3 & mask) | g3;
    h4 = (h4 & mask) | g4;

    // Convert 5 x 26-bit limbs back to 4 x 32-bit words (mod 2^128).
    var f0 = (h0 | (h1 << 26)) & 0xffffffff;
    var f1 = ((h1 >>> 6) | (h2 << 20)) & 0xffffffff;
    var f2 = ((h2 >>> 12) | (h3 << 14)) & 0xffffffff;
    var f3 = ((h3 >>> 18) | (h4 << 8)) & 0xffffffff;

    // Add s (second half of one-time key) mod 2^128.
    var acc = f0 + _readLe32(oneTimeKey, 16);
    f0 = acc & 0xffffffff;
    acc = f1 + _readLe32(oneTimeKey, 20) + (acc >>> 32);
    f1 = acc & 0xffffffff;
    acc = f2 + _readLe32(oneTimeKey, 24) + (acc >>> 32);
    f2 = acc & 0xffffffff;
    acc = f3 + _readLe32(oneTimeKey, 28) + (acc >>> 32);
    f3 = acc & 0xffffffff;

    final tag = Uint8List(tagLength);
    _writeLe32(tag, 0, f0);
    _writeLe32(tag, 4, f1);
    _writeLe32(tag, 8, f2);
    _writeLe32(tag, 12, f3);
    block.fillRange(0, 16, 0);
    return tag;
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
      if (counter > 0xffffffff) {
        throw StateError('ChaCha20 block counter overflow.');
      }
      final block = _chacha20Block(key, counter, nonce);
      counter += 1;
      final limit = offset + 64 < input.length ? 64 : input.length - offset;
      for (var i = 0; i < limit; i++) {
        output[offset + i] = input[offset + i] ^ block[i];
      }
      block.fillRange(0, block.length, 0);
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
}
