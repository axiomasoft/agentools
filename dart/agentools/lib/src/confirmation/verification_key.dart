import 'dart:typed_data';

import 'key_id.dart';
import 'key_state.dart';

final class VerificationKey {
  VerificationKey({
    required this.id,
    required this.algorithm,
    required List<int> secret,
    required this.state,
  }) : _secret = _copyValidatedSecret(secret) {
    if (algorithm != 'HS256') {
      _secret.fillRange(0, _secret.length, 0);
      throw ArgumentError('Verification keys allow HS256 only.');
    }
  }

  final KeyId id;
  final String algorithm;
  final Uint8List _secret;
  final KeyState state;
  bool _disposed = false;

  /// Read-only view over the copied HS256 key bytes.
  List<int> get secret {
    if (_disposed) {
      throw StateError('VerificationKey has been disposed.');
    }
    return _secret.asUnmodifiableView();
  }

  bool get isDisposed => _disposed;

  bool get canVerify =>
      !_disposed && (state == KeyState.active || state == KeyState.verifyOnly);

  /// Zeroizes the key bytes in memory.
  void dispose() {
    if (!_disposed) {
      _secret.fillRange(0, _secret.length, 0);
      _disposed = true;
    }
  }

  static Uint8List _copyValidatedSecret(List<int> secret) {
    if (secret.length < 32) {
      throw ArgumentError('HS256 keys must be at least 32 bytes.');
    }
    final copy = Uint8List(secret.length);
    for (var i = 0; i < secret.length; i++) {
      final byte = secret[i];
      if (byte < 0 || byte > 255) {
        copy.fillRange(0, copy.length, 0);
        throw ArgumentError('HS256 key bytes must be in range 0..255.');
      }
      copy[i] = byte;
    }
    return copy;
  }
}
