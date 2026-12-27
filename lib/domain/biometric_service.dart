import 'dart:typed_data';

/// Availability of biometric authentication on this device.
enum BiometricStatus {
  available,
  noneEnrolled,
  noHardware,
  unsupported,
  unavailable,
}

/// Error thrown by [BiometricPlatform] operations with a stable [code]
/// (`cancelled`, `invalidated`, `no_key`, `lockout`, `unsupported`, ...).
class BiometricException implements Exception {
  final String code;
  final String? message;

  const BiometricException(this.code, [this.message]);

  bool get cancelled => code == 'cancelled';
  bool get invalidated => code == 'invalidated' || code == 'no_key';

  @override
  String toString() => 'BiometricException($code)';
}

/// Platform bridge for an optional Android Keystore-backed biometric lock.
///
/// The vault's master key is encrypted by a Keystore AES-GCM key that requires
/// biometric authentication for every use. The encrypted payload lives inside
/// the vault folder (`biometric.bin`); the Keystore key never leaves Android.
abstract class BiometricPlatform {
  Future<BiometricStatus> status();

  /// Generates/reuses the auth-bound Keystore key, prompts for biometrics, and
  /// encrypts [plaintext]. Throws [BiometricException] on cancel/failure.
  Future<Uint8List> encrypt(Uint8List plaintext);

  /// Prompts for biometrics and decrypts [ciphertext]. Throws
  /// [BiometricException] (e.g. `cancelled`, `invalidated`) on failure.
  Future<Uint8List> decrypt(Uint8List ciphertext);

  /// Deletes the Keystore key (after the last enrollment is removed).
  Future<void> deleteKey();
}
