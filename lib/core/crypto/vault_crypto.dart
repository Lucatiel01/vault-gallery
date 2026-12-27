import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'crypto_exceptions.dart';
import 'key_hierarchy.dart';
import 'password_kdf.dart';
import 'recovery_key.dart';
import 'secure_bytes.dart';
import 'vault_header.dart';

/// High-level vault key operations: create, unlock, change password,
/// regenerate recovery key.
class VaultCrypto {
  final PasswordKdf kdf;

  VaultCrypto({PasswordKdf? kdf}) : kdf = kdf ?? const Argon2PasswordKdf();

  /// Creates a brand-new vault's header and key hierarchy.
  Future<CreatedVaultCrypto> createVault({
    required String password,
    KdfParams? kdfParams,
    Uint8List? vaultId,
    Uint8List? masterKey,
    RecoveryKey? recoveryKey,
    DateTime? now,
  }) async {
    final params = kdfParams ?? KdfParams.generate();
    final id = vaultId ?? randomBytes(VaultHeader.vaultIdLength);
    final createdAtMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final mk = masterKey ?? randomBytes(32);
    final rk = recoveryKey ?? RecoveryKey.generate();
    final passwordKey = await kdf.derive(
      password: password,
      salt: params.salt,
      memoryKiB: params.memoryKiB,
      iterations: params.iterations,
      parallelism: params.parallelism,
    );
    final rkBytes = rk.keyBytes;
    try {
      final passwordSlot = await KeyWrapper.wrap(
        keyBytes: mk,
        wrappingKey: SecretKey(passwordKey),
        aad: VaultHeader.passwordSlotAadFor(
          vaultId: id,
          createdAtMs: createdAtMs,
          kdf: params,
        ),
      );
      final recoverySlot = await KeyWrapper.wrap(
        keyBytes: mk,
        wrappingKey: SecretKey(rkBytes),
        aad: VaultHeader.recoverySlotAadFor(
          vaultId: id,
          createdAtMs: createdAtMs,
        ),
      );
      final header = VaultHeader(
        vaultId: id,
        createdAtMs: createdAtMs,
        kdf: params,
        passwordSlot: passwordSlot,
        recoverySlot: recoverySlot,
      );
      final subkeys = await KeyDerivation.deriveSubkeys(
        masterKey: mk,
        vaultId: id,
      );
      return CreatedVaultCrypto(
        header: header,
        recoveryKey: rk,
        masterKey: mk,
        subkeys: subkeys,
      );
    } finally {
      wipeBytes(passwordKey);
      wipeBytes(rkBytes);
    }
  }

  /// Unwraps the master key with the password against [header].
  ///
  /// Throws [AuthenticationException] on a wrong password or tampered header.
  Future<UnlockedVaultKeys> unlockWithPassword({
    required VaultHeader header,
    required String password,
  }) async {
    final passwordKey = await kdf.derive(
      password: password,
      salt: header.kdf.salt,
      memoryKiB: header.kdf.memoryKiB,
      iterations: header.kdf.iterations,
      parallelism: header.kdf.parallelism,
    );
    try {
      return await _unwrap(
        header: header,
        slot: header.passwordSlot,
        wrappingKey: SecretKey(passwordKey),
        aad: header.passwordSlotAad(),
      );
    } finally {
      wipeBytes(passwordKey);
    }
  }

  /// Unwraps the master key with a recovery key against [header].
  Future<UnlockedVaultKeys> unlockWithRecovery({
    required VaultHeader header,
    required RecoveryKey recoveryKey,
  }) async {
    final rkBytes = recoveryKey.keyBytes;
    try {
      return await _unwrap(
        header: header,
        slot: header.recoverySlot,
        wrappingKey: SecretKey(rkBytes),
        aad: header.recoverySlotAad(),
      );
    } finally {
      wipeBytes(rkBytes);
    }
  }

  Future<UnlockedVaultKeys> _unwrap({
    required VaultHeader header,
    required Uint8List slot,
    required SecretKey wrappingKey,
    required List<int> aad,
  }) async {
    final masterKey = await KeyWrapper.unwrap(
      wrapped: slot,
      wrappingKey: wrappingKey,
      aad: aad,
      expectedLength: 32,
    );
    final subkeys = await KeyDerivation.deriveSubkeys(
      masterKey: masterKey,
      vaultId: header.vaultId,
    );
    return UnlockedVaultKeys(
      header: header,
      masterKey: masterKey,
      subkeys: subkeys,
    );
  }

  /// Re-wraps the existing master key under a new password (new salt/params).
  /// Returns the updated header; file keys and blobs are untouched.
  Future<VaultHeader> changePassword({
    required UnlockedVaultKeys current,
    required String newPassword,
    KdfParams? newKdfParams,
  }) async {
    final params = newKdfParams ?? KdfParams.generate();
    final passwordKey = await kdf.derive(
      password: newPassword,
      salt: params.salt,
      memoryKiB: params.memoryKiB,
      iterations: params.iterations,
      parallelism: params.parallelism,
    );
    try {
      final newSlot = await KeyWrapper.wrap(
        keyBytes: current.masterKey,
        wrappingKey: SecretKey(passwordKey),
        aad: VaultHeader.passwordSlotAadFor(
          vaultId: current.header.vaultId,
          createdAtMs: current.header.createdAtMs,
          kdf: params,
        ),
      );
      return current.header.copyWith(kdf: params, passwordSlot: newSlot);
    } finally {
      wipeBytes(passwordKey);
    }
  }

  /// Replaces the recovery slot with a fresh recovery key. The old key stops
  /// working immediately once the new header is persisted.
  Future<({VaultHeader header, RecoveryKey recoveryKey})>
  regenerateRecoveryKey({required UnlockedVaultKeys current}) async {
    final recoveryKey = RecoveryKey.generate();
    final rkBytes = recoveryKey.keyBytes;
    try {
      final newSlot = await KeyWrapper.wrap(
        keyBytes: current.masterKey,
        wrappingKey: SecretKey(rkBytes),
        aad: VaultHeader.recoverySlotAadFor(
          vaultId: current.header.vaultId,
          createdAtMs: current.header.createdAtMs,
        ),
      );
      return (
        header: current.header.copyWith(recoverySlot: newSlot),
        recoveryKey: recoveryKey,
      );
    } finally {
      wipeBytes(rkBytes);
    }
  }
}
