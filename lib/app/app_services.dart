import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/crypto/vault_crypto.dart';
import '../data/android_backup_platform.dart';
import '../data/android_biometric_platform.dart';
import '../data/android_export_platform.dart';
import '../data/db/database_connection.dart';
import '../data/photo_manager_media_source.dart';
import '../data/vault_store.dart';
import '../domain/attempt_tracker.dart';
import '../domain/backup_service.dart';
import '../domain/biometric_service.dart';
import '../domain/export_service.dart';
import '../domain/import_service.dart';
import '../domain/models.dart';
import '../domain/note_service.dart';
import '../domain/trash_service.dart';
import '../domain/vault_manager.dart';
import '../domain/vault_session.dart';

/// Long-lived app services wired together at startup.
class AppServices {
  final VaultStore vaultStore;
  final VaultManager vaultManager;
  final AttemptTracker attemptTracker;
  final BackupService backupService;
  final PhotoManagerMediaSource mediaSource;
  final ExportPlatform exportPlatform;
  final BiometricPlatform biometricPlatform;
  final Directory videoTempDir;
  final DateTime Function() clock;

  AppServices({
    required this.vaultStore,
    required this.vaultManager,
    required this.attemptTracker,
    required this.backupService,
    required this.mediaSource,
    ExportPlatform? exportPlatform,
    BiometricPlatform? biometricPlatform,
    required this.videoTempDir,
    DateTime Function()? clock,
  }) : exportPlatform = exportPlatform ?? AndroidExportPlatform(),
       biometricPlatform = biometricPlatform ?? AndroidBiometricPlatform(),
       clock = clock ?? DateTime.now;

  static Future<AppServices> bootstrap() async {
    final support = await getApplicationSupportDirectory();
    final temp = await getTemporaryDirectory();
    final vaultStore = VaultStore(Directory(p.join(support.path, 'vaults')));
    final attemptTracker = AttemptTracker(
      file: File(p.join(support.path, 'attempts.json')),
    );
    final vaultManager = VaultManager(
      store: vaultStore,
      crypto: VaultCrypto(),
      attempts: attemptTracker,
      initializeDatabase: initializeVaultDatabase,
    );
    final backupService = BackupService(
      platform: AndroidBackupPlatform(),
      store: vaultStore,
    );
    final videoTempDir = Directory(p.join(temp.path, 'vault_tmp'));
    await videoTempDir.create(recursive: true);
    return AppServices(
      vaultStore: vaultStore,
      vaultManager: vaultManager,
      attemptTracker: attemptTracker,
      backupService: backupService,
      mediaSource: PhotoManagerMediaSource(),
      videoTempDir: videoTempDir,
    );
  }

  ImportService createImportService(VaultSession session) {
    return ImportService(
      repository: session.repository,
      blobStore: session.blobStore,
      wrapKey: session.wrapKey,
      vaultId: session.header.vaultId,
      mediaSource: mediaSource,
      clock: clock,
    );
  }

  TrashService createTrashService(VaultSession session) {
    return TrashService(
      repository: session.repository,
      blobStore: session.blobStore,
      clock: clock,
    );
  }

  NoteService createNoteService(VaultSession session) {
    return NoteService(
      repository: session.repository,
      blobStore: session.blobStore,
      clock: clock,
    );
  }

  Future<ExportOutcome> exportItemDecrypted(
    VaultSession session,
    VaultItem item,
  ) {
    return ExportService(
      platform: exportPlatform,
      tempDir: videoTempDir,
      clock: clock,
    ).exportItem(blobStore: session.blobStore, item: item);
  }

  /// Deletes the decrypted-video temp directory and recreates it empty.
  Future<void> cleanVideoTempDir() async {
    try {
      if (await videoTempDir.exists()) {
        await videoTempDir.delete(recursive: true);
      }
    } on FileSystemException {
      // Best effort; individual files are removed on player dispose too.
    }
    await videoTempDir.create(recursive: true);
  }

  static const String appName = 'Vault Gallery';
  static const String appVersion = '1.0.0';
  static const String aboutText =
      'Vault Gallery keeps photos, videos, and notes encrypted on this '
      'device. Everything is offline: the app has no internet permission. '
      'There is no cloud sync and no analytics.';
}
