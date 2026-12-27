import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/crypto/crypto_exceptions.dart';
import '../core/crypto/secure_bytes.dart';
import '../data/vault_store.dart';
import 'vault_session.dart';

/// Thrown when an exported backup archive fails verification.
class BackupException implements Exception {
  final String message;
  const BackupException(this.message);
  @override
  String toString() => 'BackupException: $message';
}

/// Platform bridge for encrypted local backup export/restore.
///
/// Android implementation creates a `.vgbackup` zip archive via SAF
/// (ACTION_CREATE_DOCUMENT / ACTION_OPEN_DOCUMENT) in MainActivity.
abstract class BackupPlatform {
  /// Lets the user choose where to save the backup file.
  /// Returns an opaque URI or null if cancelled.
  Future<String?> pickExportFile({required String suggestedName});

  /// Lets the user choose a backup archive. Returns an opaque URI or null.
  Future<String?> pickBackupFile();

  /// Writes a zip archive containing header.bin, vault.db, blobs/, thumbs/
  /// from [sourceVaultPath] to [destinationUri]. Ciphertext only.
  Future<void> exportVault({
    required String sourceVaultPath,
    required String destinationUri,
  });

  /// Extracts the backup archive at [sourceUri] into the empty [destinationPath].
  Future<void> importVault({
    required String sourceUri,
    required String destinationPath,
  });

  /// Re-opens the archive written to [fileUri] and checks zip integrity
  /// (CRCs), header magic/size, and that header.bin + vault.db are present.
  Future<void> verifyExportedArchive({required String fileUri});
}

/// Minimal encrypted local backup: the exported archive IS the vault folder
/// (header + SQLCipher db + encrypted blobs). No plaintext ever leaves the app,
/// and there is no separate backup password: the vault password / recovery key
/// from the time of the backup opens it.
class BackupService {
  final BackupPlatform platform;
  final VaultStore store;
  final DateTime Function() clock;

  BackupService({
    required this.platform,
    required this.store,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  /// Returns false when the user cancelled the save dialog.
  Future<bool> exportVault(VaultSession session) async {
    final now = clock();
    final suggested =
        'vault-backup-'
        '${now.year.toString().padLeft(4, '0')}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}-'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}.vgbackup';
    final destinationUri = await platform.pickExportFile(
      suggestedName: suggested,
    );
    if (destinationUri == null) return false;
    // Make the main DB file self-contained before snapshotting. No writes
    // happen during export: the UI awaits this call and import is guarded.
    await session.database
        .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
        .get();
    await platform.exportVault(
      sourceVaultPath: session.location.directory.path,
      destinationUri: destinationUri,
    );
    // Read the archive back: every entry is fully decompressed (validating
    // CRCs) and header.bin/vault.db are checked before reporting success.
    await platform.verifyExportedArchive(fileUri: destinationUri);
    return true;
  }

  /// Picks a backup archive and restores it into a fresh random vault folder.
  /// Returns null when cancelled. Throws [VaultFormatException] if invalid.
  Future<VaultLocation?> restoreVault() async {
    final sourceUri = await platform.pickBackupFile();
    if (sourceUri == null) return null;
    await store.ensureRoot();

    Directory? dir;
    for (var attempt = 0; attempt < 8; attempt++) {
      final folderId = bytesToHex(randomBytes(16));
      final candidate = Directory(p.join(store.vaultsRoot.path, folderId));
      if (await candidate.exists()) continue;
      await candidate.create(recursive: true);
      dir = candidate;
      break;
    }
    if (dir == null) {
      throw const VaultFormatException('Could not allocate a vault folder');
    }

    try {
      await platform.importVault(
        sourceUri: sourceUri,
        destinationPath: dir.path,
      );
      final location = VaultLocation(
        folderId: p.basename(dir.path),
        directory: dir,
      );
      if (!await location.headerFile.exists() ||
          !await location.dbFile.exists()) {
        throw const VaultFormatException(
          'Backup is missing header.bin or vault.db',
        );
      }
      await location.blobsDir.create(recursive: true);
      await location.thumbsDir.create(recursive: true);
      // Validates magic/version/length before accepting the backup.
      await store.readHeader(location);
      return location;
    } catch (_) {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      rethrow;
    }
  }
}
