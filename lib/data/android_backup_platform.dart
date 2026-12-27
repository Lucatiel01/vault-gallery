import 'package:flutter/services.dart';

import '../domain/backup_service.dart';

/// Android platform channel bridge for encrypted zip backup export/restore.
/// Implemented in MainActivity.kt (SAF CreateDocument / OpenDocument + zip).
class AndroidBackupPlatform implements BackupPlatform {
  static const MethodChannel _channel = MethodChannel('vault_gallery/backup');

  @override
  Future<String?> pickExportFile({required String suggestedName}) {
    return _channel.invokeMethod<String>('pickExportFile', {
      'suggestedName': suggestedName,
    });
  }

  @override
  Future<String?> pickBackupFile() {
    return _channel.invokeMethod<String>('pickBackupFile');
  }

  @override
  Future<void> exportVault({
    required String sourceVaultPath,
    required String destinationUri,
  }) {
    return _channel.invokeMethod<void>('exportVault', {
      'sourcePath': sourceVaultPath,
      'destinationUri': destinationUri,
    });
  }

  @override
  Future<void> importVault({
    required String sourceUri,
    required String destinationPath,
  }) {
    return _channel.invokeMethod<void>('importVault', {
      'sourceUri': sourceUri,
      'destinationPath': destinationPath,
    });
  }

  @override
  Future<void> verifyExportedArchive({required String fileUri}) {
    return _channel.invokeMethod<void>('verifyVault', {'sourceUri': fileUri});
  }
}
