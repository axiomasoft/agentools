import 'dart:typed_data';

import 'confirmation_failure.dart';
import 'key_id.dart';
import 'key_state.dart';

/// Active HS256 signing material. Verify-only/compromised/retired keys cannot be constructed here.
final class SigningKey {
  SigningKey({
    required this.id,
    required this.algorithm,
    required List<int> secret,
    this.state = KeyState.active,
  }) : _secret = _copyValidatedSecret(secret) {
    if (algorithm != 'HS256') {
      _secret.fillRange(0, _secret.length, 0);
      throw ArgumentError('Signing keys allow HS256 only.');
    }
    if (state != KeyState.active) {
      _secret.fillRange(0, _secret.length, 0);
      throw ConfirmationFailure.keyDenied();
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
      throw StateError('SigningKey has been disposed.');
    }
    return _secret.asUnmodifiableView();
  }

  bool get isDisposed => _disposed;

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
