import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/crypto/crypto_exceptions.dart';
import '../core/crypto/recovery_key.dart';
import '../core/crypto/secure_bytes.dart';
import '../data/vault_store.dart';
import '../domain/biometric_service.dart';
import '../domain/export_service.dart';
import '../domain/models.dart';
import '../domain/vault_manager.dart';
import '../domain/vault_session.dart';
import 'app_services.dart';

sealed class AppState {
  const AppState();
}

class AppBooting extends AppState {
  const AppBooting();
}

class AppNeedsSetup extends AppState {
  const AppNeedsSetup();
}

class AppLocked extends AppState {
  const AppLocked();
}

class AppUnlocked extends AppState {
  final VaultSession session;
  const AppUnlocked(this.session);
}

enum UnlockResult { success, wrongPassword, lockedOut, error }

enum RestoreOutcome { restored, cancelled, failed }

enum BackupOutcome { saved, cancelled, failed }

enum BiometricUnlockResult { success, noEnrollment, cancelled, failed }

/// Owns the locked/unlocked lifecycle and all mutating operations that need
/// to refresh the UI. Sensitive operations (create/unlock/lock) live here.
class AppController extends StateNotifier<AppState> {
  final AppServices services;
  final void Function() onDataChanged;
  final Uuid _uuid = const Uuid();

  int _systemDialogDepth = 0;
  int lockGraceSeconds = 0;
  UnlockedKeys? _pendingRecovery;

  AppController(this.services, this.onDataChanged) : super(const AppBooting());

  VaultSession? get session =>
      state is AppUnlocked ? (state as AppUnlocked).session : null;

  bool get isSystemDialogInFlight => _systemDialogDepth > 0;

  /// Tracks a platform dialog/picker that temporarily moves the app out of the
  /// foreground; auto-lock is suppressed until [action] completes.
  Future<T> runWithSystemDialog<T>(Future<T> Function() action) async {
    _systemDialogDepth++;
    try {
      return await action();
    } finally {
      if (_systemDialogDepth > 0) _systemDialogDepth--;
    }
  }

  Future<void> init() async {
    try {
      await services.cleanVideoTempDir();
    } catch (_) {}
    var hasVaults = false;
    try {
      hasVaults = await services.vaultManager.hasVaults();
    } catch (_) {
      hasVaults = false;
    }
    if (!mounted) return;
    state = hasVaults ? const AppLocked() : const AppNeedsSetup();
  }

  /// Creates a vault (first-run real vault or an additional/decoy vault).
  /// Does not unlock it; callers show the recovery key and then either unlock
  /// or return to the current screen.
  Future<VaultCreation> createVault(String password) {
    return services.vaultManager.createVault(password: password);
  }

  Future<UnlockResult> unlock(String password) async {
    try {
      final unlocked = await services.vaultManager.unlockWithPassword(password);
      if (unlocked == null) return UnlockResult.wrongPassword;
      await _openSession(unlocked);
      return UnlockResult.success;
    } on LockoutException {
      return UnlockResult.lockedOut;
    } catch (_) {
      return UnlockResult.error;
    }
  }

  Future<void> _openSession(UnlockedKeys unlocked) async {
    final session = await VaultSession.open(unlocked: unlocked);
    _pendingRecovery = null;

    try {
      await services.cleanVideoTempDir();
    } catch (_) {}

    // Maintenance: orphan ciphertext sweep, then expired-trash purge.
    try {
      final trash = services.createTrashService(session);
      await trash.sweepOrphans();
      await trash.purgeExpired();
    } catch (_) {
      // Maintenance must never block unlocking.
    }

    try {
      final raw = await session.repository.getSetting('lock_grace_seconds');
      final parsed = int.tryParse(raw ?? '') ?? 0;
      lockGraceSeconds = parsed < 0 ? 0 : parsed;
    } catch (_) {
      lockGraceSeconds = 0;
    }

    if (!mounted) {
      await session.close();
      return;
    }
    state = AppUnlocked(session);
    unawaited(_resumeImportsAfterUnlock(session));
  }

  Future<void> _resumeImportsAfterUnlock(VaultSession session) async {
    try {
      final importer = services.createImportService(session);
      final outcomes = await runWithSystemDialog(
        () => importer.resumeOpenJobs(),
      );
      if (outcomes.isNotEmpty) onDataChanged();
    } catch (_) {
      // Any failure is already journaled per job.
    }
  }

  Future<void> lock() async {
    final current = state;
    if (current is! AppUnlocked) return;
    _pendingRecovery = null;
    state = const AppLocked();
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
    try {
      await services.cleanVideoTempDir();
    } catch (_) {}
    try {
      await current.session.close();
    } catch (_) {}
  }

  void notifyDataChanged() => onDataChanged();

  // ---------------------------------------------------------------------------
  // Items
  // ---------------------------------------------------------------------------

  // ---------------------------------------------------------------------------
  // Bulk selection operations
  // ---------------------------------------------------------------------------

  Future<void> setFavoriteMany(
    Iterable<String> itemIds,
    bool isFavorite,
  ) async {
    final s = session;
    if (s == null) return;
    final ids = itemIds.toList(growable: false);
    if (ids.isEmpty) return;
    await s.repository.transaction(() async {
      for (final id in ids) {
        await s.repository.setFavorite(id, isFavorite);
      }
    });
    onDataChanged();
  }

  Future<int> moveManyToTrash(Iterable<String> itemIds) async {
    final s = session;
    if (s == null) return 0;
    final count = await services.createTrashService(s).moveManyToTrash(itemIds);
    if (count > 0) onDataChanged();
    return count;
  }

  Future<int> restoreManyFromTrash(Iterable<String> itemIds) async {
    final s = session;
    if (s == null) return 0;
    final count = await services.createTrashService(s).restoreMany(itemIds);
    if (count > 0) onDataChanged();
    return count;
  }

  Future<int> purgeManyNow(Iterable<String> itemIds) async {
    final s = session;
    if (s == null) return 0;
    final count = await services.createTrashService(s).purgeMany(itemIds);
    if (count > 0) onDataChanged();
    return count;
  }

  Future<int> addManyToAlbum(String albumId, Iterable<String> itemIds) async {
    final s = session;
    if (s == null) return 0;
    final ids = itemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    final nowMs = services.clock().millisecondsSinceEpoch;
    await s.repository.transaction(() async {
      for (final id in ids) {
        await s.repository.addToAlbum(albumId, id, addedAtMs: nowMs);
      }
    });
    onDataChanged();
    return ids.length;
  }

  Future<int> removeManyFromAlbum(
    String albumId,
    Iterable<String> itemIds,
  ) async {
    final s = session;
    if (s == null) return 0;
    final ids = itemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    await s.repository.transaction(() async {
      for (final id in ids) {
        await s.repository.removeFromAlbum(albumId, id);
      }
    });
    onDataChanged();
    return ids.length;
  }

  /// Moves items from one album to another (add to target, remove from source).
  Future<int> moveManyToAlbum({
    required String? fromAlbumId,
    required String toAlbumId,
    required Iterable<String> itemIds,
  }) async {
    final s = session;
    if (s == null) return 0;
    final ids = itemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    final nowMs = services.clock().millisecondsSinceEpoch;
    await s.repository.transaction(() async {
      for (final id in ids) {
        await s.repository.addToAlbum(toAlbumId, id, addedAtMs: nowMs);
        if (fromAlbumId != null && fromAlbumId != toAlbumId) {
          await s.repository.removeFromAlbum(fromAlbumId, id);
        }
      }
    });
    onDataChanged();
    return ids.length;
  }

  Future<void> toggleFavorite(VaultItem item) async {
    final s = session;
    if (s == null) return;
    await s.repository.setFavorite(item.id, !item.isFavorite);
    onDataChanged();
  }

  Future<void> moveToTrash(String itemId) async {
    final s = session;
    if (s == null) return;
    await services.createTrashService(s).moveToTrash(itemId);
    onDataChanged();
  }

  Future<void> restoreFromTrash(String itemId) async {
    final s = session;
    if (s == null) return;
    await services.createTrashService(s).restore(itemId);
    onDataChanged();
  }

  Future<void> purgeNow(String itemId) async {
    final s = session;
    if (s == null) return;
    await services.createTrashService(s).purgeNow(itemId);
    onDataChanged();
  }

  Future<int> purgeExpiredNow() async {
    final s = session;
    if (s == null) return 0;
    final count = await services.createTrashService(s).purgeExpired();
    if (count > 0) onDataChanged();
    return count;
  }

  // ---------------------------------------------------------------------------
  // Notes
  // ---------------------------------------------------------------------------

  Future<VaultItem?> saveNote({
    VaultItem? existing,
    required String title,
    required String body,
  }) async {
    final s = session;
    if (s == null) return null;
    try {
      final notes = services.createNoteService(s);
      final item =
          existing == null
              ? await notes.createNote(title: title, body: body)
              : await notes.updateNote(existing, title: title, body: body);
      onDataChanged();
      return item;
    } catch (_) {
      return null;
    }
  }

  Future<String> readNoteBody(VaultItem item) async {
    final s = session;
    if (s == null) throw StateError('Vault is locked');
    return services.createNoteService(s).readNoteBody(item);
  }

  // ---------------------------------------------------------------------------
  // Albums
  // ---------------------------------------------------------------------------

  Future<Album?> createAlbum(String name) async {
    final s = session;
    final trimmed = name.trim();
    if (s == null || trimmed.isEmpty) return null;
    final now = services.clock().millisecondsSinceEpoch;
    final album = Album(
      id: _uuid.v4(),
      name: trimmed,
      coverItemId: null,
      createdAtMs: now,
      updatedAtMs: now,
    );
    await s.repository.upsertAlbum(album);
    onDataChanged();
    return album;
  }

  Future<void> deleteAlbum(String albumId) async {
    final s = session;
    if (s == null) return;
    await s.repository.deleteAlbum(albumId);
    onDataChanged();
  }

  Future<void> addToAlbum(String albumId, String itemId) async {
    final s = session;
    if (s == null) return;
    await s.repository.addToAlbum(
      albumId,
      itemId,
      addedAtMs: services.clock().millisecondsSinceEpoch,
    );
    onDataChanged();
  }

  Future<void> removeFromAlbum(String albumId, String itemId) async {
    final s = session;
    if (s == null) return;
    await s.repository.removeFromAlbum(albumId, itemId);
    onDataChanged();
  }

  Future<void> renameAlbum(String albumId, String name) async {
    final s = session;
    final trimmed = name.trim();
    if (s == null || trimmed.isEmpty) return;
    final album = await s.repository.getAlbum(albumId);
    if (album == null) return;
    await s.repository.upsertAlbum(
      album.copyWith(
        name: trimmed,
        updatedAtMs: services.clock().millisecondsSinceEpoch,
      ),
    );
    onDataChanged();
  }

  Future<void> setAlbumCover(String albumId, String itemId) async {
    final s = session;
    if (s == null) return;
    final album = await s.repository.getAlbum(albumId);
    if (album == null) return;
    await s.repository.upsertAlbum(
      album.copyWith(
        coverItemId: itemId,
        updatedAtMs: services.clock().millisecondsSinceEpoch,
      ),
    );
    onDataChanged();
  }

  Future<void> setNotePinned(VaultItem item, bool pinned) async {
    final s = session;
    if (s == null) return;
    await s.repository.updateItem(item.copyWith(pinned: pinned));
    onDataChanged();
  }

  /// Permanently deletes every item currently in Trash.
  Future<int> emptyTrash() async {
    final s = session;
    if (s == null) return 0;
    final items = await s.repository.listTrashItems();
    if (items.isEmpty) return 0;
    final count = await services
        .createTrashService(s)
        .purgeMany(items.map((e) => e.id));
    if (count > 0) onDataChanged();
    return count;
  }

  // ---------------------------------------------------------------------------
  // Biometric unlock (optional, single-vault enrollment)
  // ---------------------------------------------------------------------------

  /// Enrolls the current vault for fingerprint unlock. Encryption of the
  /// master key happens inside Android Keystore after a biometric prompt.
  /// Returns null on success or a user-readable error.
  Future<String?> enableBiometricUnlock() async {
    final s = session;
    if (s == null) return 'Vault is locked';
    final payload = Uint8List(48);
    payload.setRange(0, 16, s.header.vaultId);
    payload.setRange(16, 48, s.masterKey);
    Uint8List? encrypted;
    try {
      encrypted = await runWithSystemDialog(
        () => services.biometricPlatform.encrypt(payload),
      );
    } on BiometricException catch (e) {
      if (e.cancelled) return 'Biometric setup was cancelled.';
      if (e.code == 'lockout') {
        return 'Biometric authentication is temporarily locked out.';
      }
      if (e.code == 'none_enrolled') {
        return 'Set up a fingerprint in system settings first.';
      }
      if (e.code == 'unsupported' ||
          e.code == 'no_hardware' ||
          e.code == 'unavailable') {
        return 'Biometric unlock is not available on this device.';
      }
      return 'Could not enable biometric unlock.';
    } catch (_) {
      return 'Could not enable biometric unlock.';
    } finally {
      wipeBytes(payload);
    }
    if (encrypted == null || encrypted.isEmpty) {
      return 'Could not enable biometric unlock.';
    }
    try {
      await services.vaultManager.clearOtherBiometricEnrollments(s.location);
      await s.location.biometricFile.writeAsBytes(encrypted, flush: true);
    } catch (_) {
      return 'Could not save biometric enrollment.';
    }
    onDataChanged();
    return null;
  }

  /// Removes the current vault's biometric enrollment. The shared Keystore
  /// key is deleted when no vault has an enrollment left.
  Future<String?> disableBiometricUnlock() async {
    final s = session;
    if (s == null) return 'Vault is locked';
    try {
      if (await s.location.biometricFile.exists()) {
        await s.location.biometricFile.delete();
      }
      if (!await services.vaultManager.hasBiometricEnrollment()) {
        await services.biometricPlatform.deleteKey();
      }
      onDataChanged();
      return null;
    } catch (_) {
      return 'Could not disable biometric unlock.';
    }
  }

  /// Prompts for the enrolled biometric and opens the vault it protects.
  Future<BiometricUnlockResult> unlockWithBiometrics() async {
    List<VaultLocation> enrolled;
    try {
      enrolled = await services.vaultManager.listBiometricVaults();
    } catch (_) {
      return BiometricUnlockResult.failed;
    }
    if (enrolled.isEmpty) return BiometricUnlockResult.noEnrollment;
    final location = enrolled.first;
    Uint8List blob;
    try {
      blob = await location.biometricFile.readAsBytes();
    } catch (_) {
      return BiometricUnlockResult.failed;
    }
    Uint8List payload;
    try {
      payload = await services.biometricPlatform.decrypt(blob);
    } on BiometricException catch (e) {
      if (e.cancelled) return BiometricUnlockResult.cancelled;
      if (e.invalidated) {
        try {
          await location.biometricFile.delete();
        } catch (_) {}
      }
      return BiometricUnlockResult.failed;
    } catch (_) {
      return BiometricUnlockResult.failed;
    }
    if (payload.length != 48) {
      wipeBytes(payload);
      return BiometricUnlockResult.failed;
    }
    final vaultId = Uint8List.fromList(payload.sublist(0, 16));
    final masterKey = Uint8List.fromList(payload.sublist(16, 48));
    wipeBytes(payload);
    final unlocked = await services.vaultManager.unlockWithBiometricPayload(
      location: location,
      vaultId: vaultId,
      masterKey: masterKey,
    );
    if (unlocked == null) return BiometricUnlockResult.failed;
    try {
      await _openSession(unlocked);
      return BiometricUnlockResult.success;
    } catch (_) {
      wipeBytes(masterKey);
      return BiometricUnlockResult.failed;
    }
  }

  // ---------------------------------------------------------------------------
  // Security settings
  // ---------------------------------------------------------------------------

  Future<void> updateLockGraceSeconds(int seconds) async {
    final s = session;
    if (s == null) return;
    final clamped = seconds < 0 ? 0 : seconds;
    await s.repository.setSetting('lock_grace_seconds', clamped.toString());
    lockGraceSeconds = clamped;
    onDataChanged();
  }

  Future<String?> changePassword(
    String currentPassword,
    String newPassword,
  ) async {
    final s = session;
    if (s == null) return 'Vault is locked';
    try {
      final header = await services.vaultManager.changePasswordChecked(
        unlocked: s.toUnlockedKeys(),
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      if (header == null) return 'Current password is incorrect';
      s.header = header;
      return null;
    } on WeakPasswordException catch (e) {
      return e.message;
    } catch (_) {
      return 'Could not change password';
    }
  }

  /// Exports a decrypted copy of one item through SAF. The caller must show
  /// the plaintext-export warning before invoking this.
  Future<ExportOutcome> exportDecryptedItem(String itemId) async {
    final s = session;
    if (s == null) return ExportOutcome.failed;
    try {
      final item = await s.repository.getItem(itemId);
      if (item == null) return ExportOutcome.failed;
      return await runWithSystemDialog(
        () => services.exportItemDecrypted(s, item),
      );
    } catch (_) {
      return ExportOutcome.failed;
    }
  }

  /// Permanently deletes the currently unlocked vault and all of its data
  /// (header, database, encrypted blobs, thumbnails). Requires the vault's
  /// current password. Other vaults and exported backups are untouched.
  ///
  /// On success the app leaves [AppUnlocked]: it shows the unlock screen if
  /// other vaults remain, or the first-run setup screen if none do. Returns
  /// null on success, or an error message.
  Future<String?> deleteCurrentVault(String currentPassword) async {
    final s = session;
    if (s == null) return 'Vault is locked';
    final keys = s.toUnlockedKeys();
    bool verified;
    try {
      verified = await services.vaultManager.verifyPassword(
        unlocked: keys,
        currentPassword: currentPassword,
      );
    } catch (_) {
      return 'Could not verify password';
    }
    if (!verified) return 'Wrong password';

    _pendingRecovery = null;
    // Drop decrypted UI resources and close the DB before unlinking files.
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
    try {
      await services.cleanVideoTempDir();
    } catch (_) {}
    try {
      await s.close();
    } catch (_) {}

    try {
      await services.vaultManager.deleteVault(keys);
    } catch (_) {
      if (mounted) state = const AppLocked();
      return 'Could not delete the vault data';
    }
    try {
      if (!await services.vaultManager.hasBiometricEnrollment()) {
        await services.biometricPlatform.deleteKey();
      }
    } catch (_) {
      // Best effort cleanup of the Keystore key.
    }

    var hasVaults = true;
    try {
      hasVaults = await services.vaultManager.hasVaults();
    } catch (_) {
      hasVaults = true;
    }
    if (!mounted) return null;
    state = hasVaults ? const AppLocked() : const AppNeedsSetup();
    return null;
  }

  Future<({RecoveryKey? key, String? error})> regenerateRecoveryKey(
    String currentPassword,
  ) async {
    final s = session;
    if (s == null) return (key: null, error: 'Vault is locked');
    try {
      final result = await services.vaultManager.regenerateRecoveryKey(
        unlocked: s.toUnlockedKeys(),
        currentPassword: currentPassword,
      );
      if (result == null) return (key: null, error: 'Wrong password');
      s.header = result.header;
      return (key: result.recoveryKey, error: null);
    } catch (_) {
      return (key: null, error: 'Could not regenerate recovery key');
    }
  }

  // ---------------------------------------------------------------------------
  // Recovery flow
  // ---------------------------------------------------------------------------

  /// Validates a recovery key and stages the unlocked vault for a password
  /// reset. Returns null on success, or an error message.
  Future<String?> beginRecovery(String input) async {
    final key = RecoveryKey.tryParse(input);
    if (key == null) {
      return 'That recovery key is not valid. Check it for typos.';
    }
    try {
      final unlocked = await services.vaultManager.unlockWithRecoveryKey(key);
      if (unlocked == null) {
        return 'That recovery key does not match any vault on this device.';
      }
      _pendingRecovery = unlocked;
      return null;
    } catch (_) {
      return 'Could not check the recovery key';
    }
  }

  Future<String?> completeRecovery(String newPassword) async {
    final pending = _pendingRecovery;
    if (pending == null) return 'Start again with your recovery key.';
    try {
      final newHeader = await services.vaultManager.changePassword(
        unlocked: pending,
        newPassword: newPassword,
      );
      final updated = UnlockedKeys(
        location: pending.location,
        header: newHeader,
        masterKey: pending.masterKey,
        subkeys: pending.subkeys,
        dbKeyHex: pending.dbKeyHex,
      );
      _pendingRecovery = null;
      await _openSession(updated);
      return null;
    } on WeakPasswordException catch (e) {
      return e.message;
    } catch (_) {
      return 'Could not set the new password';
    }
  }

  void cancelRecovery() {
    _pendingRecovery = null;
  }

  // ---------------------------------------------------------------------------
  // Backup
  // ---------------------------------------------------------------------------

  Future<BackupOutcome> exportBackup() async {
    final s = session;
    if (s == null) return BackupOutcome.failed;
    try {
      final saved = await runWithSystemDialog(
        () => services.backupService.exportVault(s),
      );
      if (!saved) return BackupOutcome.cancelled;
      try {
        await s.repository.setSetting(
          'last_backup_at_ms',
          '${services.clock().millisecondsSinceEpoch}',
        );
        onDataChanged();
      } catch (_) {
        // Export already succeeded; the timestamp is only for the reminder.
      }
      return BackupOutcome.saved;
    } catch (_) {
      return BackupOutcome.failed;
    }
  }

  Future<({RestoreOutcome outcome, String? error})> restoreBackup() async {
    try {
      final location = await runWithSystemDialog(
        () => services.backupService.restoreVault(),
      );
      if (location == null) {
        return (outcome: RestoreOutcome.cancelled, error: null);
      }
      if (!mounted) return (outcome: RestoreOutcome.restored, error: null);
      if (state is AppUnlocked) {
        // Restoring from Settings: close the current session (and wipe
        // decrypted resources) before showing the lock screen so the user can
        // unlock the restored vault with its own password.
        await lock();
      } else {
        state = const AppLocked();
      }
      return (outcome: RestoreOutcome.restored, error: null);
    } on VaultFormatException catch (e) {
      return (outcome: RestoreOutcome.failed, error: e.message);
    } catch (_) {
      return (
        outcome: RestoreOutcome.failed,
        error: 'Could not restore that backup',
      );
    }
  }
}
