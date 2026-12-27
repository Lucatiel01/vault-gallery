/// Base class for crypto-layer failures that are safe to show in the UI
/// without leaking secret material.
class CryptoException implements Exception {
  final String message;
  const CryptoException(this.message);

  @override
  String toString() => 'CryptoException: $message';
}

/// Wrong password / recovery key, or tampered authenticated data.
class AuthenticationException extends CryptoException {
  const AuthenticationException([super.message = 'Authentication failed']);
}

/// Malformed header or encrypted blob.
class VaultFormatException extends CryptoException {
  const VaultFormatException(super.message);
}

/// The supplied password does not satisfy the vault password policy.
class WeakPasswordException extends CryptoException {
  const WeakPasswordException(super.message);
}
