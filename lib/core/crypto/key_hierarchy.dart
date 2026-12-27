import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'crypto_exceptions.dart';
import 'secure_bytes.dart';

/// Subkeys derived from the vault master key with HKDF-SHA256.
///
/// The master key itself is never used directly with a cipher.
class VaultSubkeys {
  final SecretKey wrapKey;
  final SecretKey dbKey;

  const VaultSubkeys({required this.wrapKey, required this.dbKey});
}

class KeyDerivation {
  static const String wrapInfo = 'vault-gallery/v1/wrap-key';
  static const String dbInfo = 'vault-gallery/v1/db-key';

  static Future<VaultSubkeys> deriveSubkeys({
    required Uint8List masterKey,
    required Uint8List vaultId,
  }) async {
    if (masterKey.length != 32) {
      throw const VaultFormatException('Master key must be 32 bytes');
    }
    if (vaultId.length != 16) {
      throw const VaultFormatException('Vault id must be 16 bytes');
    }
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final wrap = await hkdf.deriveKey(
      secretKey: SecretKey(masterKey),
      nonce: vaultId,
      info: utf8.encode(wrapInfo),
    );
    final db = await hkdf.deriveKey(
      secretKey: SecretKey(masterKey),
      nonce: vaultId,
      info: utf8.encode(dbInfo),
    );
    return VaultSubkeys(wrapKey: wrap, dbKey: db);
  }
}

/// AES-256-GCM wrapping for key material.
///
/// Wire layout of a wrapped key: nonce(12) || mac(16) || ciphertext.
class KeyWrapper {
  static const int nonceLength = 12;
  static const int macLength = 16;
  static const int wrappedKeyLength = 60; // 12 + 16 + 32

  static final AesGcm _aes = AesGcm.with256bits();

  static Future<Uint8List> wrap({
    required List<int> keyBytes,
    required SecretKey wrappingKey,
    required List<int> aad,
    int expectedLength = 32,
  }) async {
    if (keyBytes.length != expectedLength) {
      throw VaultFormatException('Key to wrap must be $expectedLength bytes');
    }
    final nonce = randomBytes(nonceLength);
    final box = await _aes.encrypt(
      keyBytes,
      secretKey: wrappingKey,
      nonce: nonce,
      aad: aad,
    );
    final out = Uint8List(nonceLength + macLength + box.cipherText.length);
    out.setRange(0, nonceLength, nonce);
    out.setRange(nonceLength, nonceLength + macLength, box.mac.bytes);
    out.setRange(nonceLength + macLength, out.length, box.cipherText);
    return out;
  }

  static Future<Uint8List> unwrap({
    required Uint8List wrapped,
    required SecretKey wrappingKey,
    required List<int> aad,
    int expectedLength = 32,
  }) async {
    if (wrapped.length != nonceLength + macLength + expectedLength) {
      throw const VaultFormatException('Invalid wrapped key length');
    }
    final nonce = wrapped.sublist(0, nonceLength);
    final mac = Mac(wrapped.sublist(nonceLength, nonceLength + macLength));
    final cipherText = wrapped.sublist(nonceLength + macLength);
    try {
      final clear = await _aes.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: mac),
        secretKey: wrappingKey,
        aad: aad,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const AuthenticationException('Key unwrap failed');
    }
  }
}
