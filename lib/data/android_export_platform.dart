import 'package:flutter/services.dart';

import '../domain/export_service.dart';

/// Android platform channel bridge for exporting decrypted copies via SAF.
/// Implemented in MainActivity.kt (ACTION_CREATE_DOCUMENT + stream copy).
class AndroidExportPlatform implements ExportPlatform {
  static const MethodChannel _channel = MethodChannel('vault_gallery/export');

  @override
  Future<String?> pickExportFile({
    required String suggestedName,
    required String mimeType,
  }) {
    return _channel.invokeMethod<String>('pickExportFile', {
      'suggestedName': suggestedName,
      'mimeType': mimeType,
    });
  }

  @override
  Future<void> copyFileToUri({
    required String sourcePath,
    required String destinationUri,
  }) {
    return _channel.invokeMethod<void>('copyFileToUri', {
      'sourcePath': sourcePath,
      'destinationUri': destinationUri,
    });
  }
}
