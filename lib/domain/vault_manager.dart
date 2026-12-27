import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../core/crypto/crypto_exceptions.dart';
import '../core/crypto/key_hierarchy.dart';
import '../core/crypto/password_policy.dart';
import '../core/crypto/recovery_key.dart';
import '../core/crypto/secure_bytes.dart';
import '../core/crypto/vault_crypto.dart';
import '../core/crypto/vault_header.dart';
import '../data/vault_store.dart';
import 'attempt_tracker.dart';

/// Thrown by [VaultManager.unlockWithPassword] while a lockout is active.
class LockoutException implements Exception {
  final Duration remaining;

  const LockoutException(this.remaining);

  @override
  String toString() => 'LockoutException(${remaining.inSeconds}s remaining)';
}

/// Keys and location for an unlocked vault, before the database is opened.
class UnlockedKeys {
  final VaultLocation location;
  final VaultHeader header;
  final Uint8List masterKey;
  final VaultSubkeys subkeys;
  final String dbKeyHex;

  const UnlockedKeys({
    required this.location,
    required this.header,
    required this.masterKey,
    required this.subkeys,
    required this.dbKeyHex,
  });

  SecretKey get wrapKey => subkeys.wrapKey;

  UnlockedVaultKeys toCryptoKeys() =>
      UnlockedVaultKeys(header: header, masterKey: masterKey, subkeys: subkeys);
}

class VaultCreation {
  final String folderId;
  final VaultHeader header;
  final RecoveryKey recoveryKey;

  const VaultCreation({
    required this.folderId,
    required this.header,
    required this.recoveryKey,
  });
}

class RegeneratedRecovery {
  final VaultHeader header;
  final RecoveryKey recoveryKey;

  const RegeneratedRecovery({required this.header, required this.recoveryKey});
}

class _UnlockCandidate {
  final VaultLocation location;
  final VaultHeader header;

  const _UnlockCandidate({required this.location, required this.header});
}

class _MatchedVault {
  final _UnlockCandidate candidate;
  final UnlockedVaultKeys keys;

  const _MatchedVault({required this.candidate, required this.keys});
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Opens (and initializes the schema of) a vault database.
typedef DatabaseInitializer =
    Future<void> Function(File dbFile, String dbKeyHex);

/// Orchestrates vault creation, unlock across every header with equal KDF
/// work, password changes, recovery, and recovery-key regeneration.
class VaultManager {
  final VaultStore store;
  final VaultCrypto crypto;
  final AttemptTracker attempts;
  final DatabaseInitializer initializeDatabase;
  final KdfParams Function() kdfParamsFactory;

  VaultManager({
    required this.store,
    required this.crypto,
    required this.attempts,
    required this.initializeDatabase,
    KdfParams Function()? kdfParamsFactory,
  }) : kdfParamsFactory = kdfParamsFactory ?? KdfParams.generate;

  Future<List<VaultLocation>> listVaults() => store.listVaults();

  Future<bool> hasVaults() async => (await store.listVaults()).isNotEmpty;

  /// Creates a vault: fresh master key, password slot, recovery slot, DB.
  Future<VaultCreation> createVault({required String password}) async {
    final policyError = PasswordPolicy.validate(password);
    if (policyError != null) throw WeakPasswordException(policyError);

    final created = await crypto.createVault(
      password: password,
      kdfParams: kdfParamsFactory(),
    );
    final location = await store.createVault(header: created.header);
    try {
      final dbKeyBytes = await created.subkeys.dbKey.extractBytes();
      final dbKeyHex = bytesToHex(dbKeyBytes);
      wipeBytes(Uint8List.fromList(dbKeyBytes));
      await initializeDatabase(location.dbFile, dbKeyHex);
      // The caller re-derives keys by unlocking with the password after the
      // recovery key screen, so these copies are not kept.
      return VaultCreation(
        folderId: location.folderId,
        header: created.header,
        recoveryKey: created.recoveryKey,
      );
    } catch (_) {
      await store.deleteVault(location);
      rethrow;
    }
  }

  /// Tries [password] against every vault header.
  ///
  /// Every header gets the full KDF even after a match, so unlock time does not
  /// reveal which vault the password belongs to. Returns null when no vault
  /// matches. Throws [LockoutException] while a failed-attempt lockout is active.
  Future<UnlockedKeys?> unlockWithPassword(String password) async {
    final remaining = await attempts.remainingLockout();
    if (remaining > Duration.zero) throw LockoutException(remaining);

    final locations = await store.listVaults();
    final candidates = <_UnlockCandidate>[];
    for (final location in locations) {
      try {
        candidates.add(
          _UnlockCandidate(
            location: location,
            header: await store.readHeader(location),
          ),
        );
      } catch (_) {
        // Corrupt/unknown header: skip this vault.
      }
    }
    if (candidates.isEmpty) {
      await attempts.recordFailure();
      return null;
    }

    // Derive the KDF and attempt the unwrap for EVERY header, in parallel.
    // Each header gets the same Argon2 work even after one matches, so the
    // unlock time does not reveal which vault the password belongs to, while
    // wall time stays close to a single KDF.
    final results = await Future.wait(
      candidates.map((candidate) async {
        try {
          final keys = await crypto.unlockWithPassword(
            header: candidate.header,
            password: password,
          );
          return _MatchedVault(candidate: candidate, keys: keys);
        } on AuthenticationException {
          return null;
        }
      }),
    );

    UnlockedKeys? unlocked;
    for (final result in results) {
      if (result == null) continue;
      unlocked ??= await _toUnlockedKeys(
        result.candidate.location,
        result.keys,
      );
    }

    if (unlocked == null) {
      await attempts.recordFailure();
      return null;
    }
    await attempts.recordSuccess();
    return unlocked;
  }

  /// Tries a recovery key against every vault header (no Argon2 needed).
  Future<UnlockedKeys?> unlockWithRecoveryKey(RecoveryKey recoveryKey) async {
    final locations = await store.listVaults();
    for (final location in locations) {
      VaultHeader header;
      try {
        header = await store.readHeader(location);
      } catch (_) {
        continue;
      }
      try {
        final keys = await crypto.unlockWithRecovery(
          header: header,
          recoveryKey: recoveryKey,
        );
        return _toUnlockedKeys(location, keys);
      } on AuthenticationException {
        continue;
      }
    }
    return null;
  }

  /// Re-wraps the master key under a new password and persists the new header.
  Future<VaultHeader> changePassword({
    required UnlockedKeys unlocked,
    required String newPassword,
  }) async {
    final policyError = PasswordPolicy.validate(newPassword);
    if (policyError != null) throw WeakPasswordException(policyError);
    final newHeader = await crypto.changePassword(
      current: unlocked.toCryptoKeys(),
      newPassword: newPassword,
      newKdfParams: kdfParamsFactory(),
    );
    await store.writeHeader(unlocked.location, newHeader);
    return newHeader;
  }

  /// Changes the password after verifying [currentPassword] against
  /// [unlocked]'s own header. Returns null (and changes nothing) on a wrong
  /// current password. Throws [WeakPasswordException] for a weak new password.
  Future<VaultHeader?> changePasswordChecked({
    required UnlockedKeys unlocked,
    required String currentPassword,
    required String newPassword,
  }) async {
    final verified = await verifyPassword(
      unlocked: unlocked,
      currentPassword: currentPassword,
    );
    if (!verified) return null;
    return changePassword(unlocked: unlocked, newPassword: newPassword);
  }

  /// Checks [currentPassword] against [unlocked]'s own header only.
  Future<bool> verifyPassword({
    required UnlockedKeys unlocked,
    required String currentPassword,
  }) async {
    try {
      final check = await crypto.unlockWithPassword(
        header: unlocked.header,
        password: currentPassword,
      );
      wipeBytes(check.masterKey); // fresh copy, discard
      return true;
    } on AuthenticationException {
      return false;
    }
  }

  /// Permanently deletes the vault folder (header, database, blobs, thumbs).
  /// Callers must close any open session using it first.
  Future<void> deleteVault(UnlockedKeys unlocked) =>
      store.deleteVault(unlocked.location);

  /// Vault folders that currently have a biometric enrollment file.
  Future<List<VaultLocation>> listBiometricVaults() async {
    final enrolled = <VaultLocation>[];
    for (final location in await store.listVaults()) {
      try {
        if (await location.biometricFile.exists()) enrolled.add(location);
      } catch (_) {
        // Ignore unreadable folders.
      }
    }
    return enrolled;
  }

  Future<bool> hasBiometricEnrollment() async =>
      (await listBiometricVaults()).isNotEmpty;

  /// Removes biometric enrollment files from every vault except [keep].
  /// Biometric unlock is intentionally single-vault: enabling it in one vault
  /// replaces any enrollment in another vault.
  Future<void> clearOtherBiometricEnrollments(VaultLocation keep) async {
    for (final location in await store.listVaults()) {
      if (location.folderId == keep.folderId) continue;
      try {
        if (await location.biometricFile.exists()) {
          await location.biometricFile.delete();
        }
      } catch (_) {
        // Best effort; the unlock path only uses the first enrollment.
      }
    }
  }

  /// Validates a decrypted biometric payload against [location]'s header, then
  /// derives the vault subkeys. Wipes [masterKey] and returns null on mismatch
  /// or failure.
  Future<UnlockedKeys?> unlockWithBiometricPayload({
    required VaultLocation location,
    required Uint8List vaultId,
    required Uint8List masterKey,
  }) async {
    try {
      final header = await store.readHeader(location);
      if (!_bytesEqual(header.vaultId, vaultId)) {
        wipeBytes(masterKey);
        return null;
      }
      final subkeys = await KeyDerivation.deriveSubkeys(
        masterKey: masterKey,
        vaultId: header.vaultId,
      );
      final dbKeyBytes = await subkeys.dbKey.extractBytes();
      final dbKeyHex = bytesToHex(dbKeyBytes);
      wipeBytes(Uint8List.fromList(dbKeyBytes));
      await attempts.recordSuccess();
      return UnlockedKeys(
        location: location,
        header: header,
        masterKey: masterKey,
        subkeys: subkeys,
        dbKeyHex: dbKeyHex,
      );
    } catch (_) {
      wipeBytes(masterKey);
      return null;
    }
  }

  /// Regenerates the recovery key. Requires the current password to be
  /// re-entered; the old recovery key stops working immediately.
  Future<RegeneratedRecovery?> regenerateRecoveryKey({
    required UnlockedKeys unlocked,
    required String currentPassword,
  }) async {
    final verified = await verifyPassword(
      unlocked: unlocked,
      currentPassword: currentPassword,
    );
    if (!verified) return null;
    final result = await crypto.regenerateRecoveryKey(
      current: unlocked.toCryptoKeys(),
    );
    await store.writeHeader(unlocked.location, result.header);
    return RegeneratedRecovery(
      header: result.header,
      recoveryKey: result.recoveryKey,
    );
  }

  Future<UnlockedKeys> _toUnlockedKeys(
    VaultLocation location,
    UnlockedVaultKeys keys,
  ) async {
    final dbKeyBytes = await keys.subkeys.dbKey.extractBytes();
    final dbKeyHex = bytesToHex(dbKeyBytes);
    return UnlockedKeys(
      location: location,
      header: keys.header,
      masterKey: keys.masterKey,
      subkeys: keys.subkeys,
      dbKeyHex: dbKeyHex,
    );
  }
}
