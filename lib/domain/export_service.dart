import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/blob_store.dart';
import 'models.dart';

/// Platform bridge for exporting a decrypted copy through Android SAF.
abstract class ExportPlatform {
  /// Lets the user choose a destination via ACTION_CREATE_DOCUMENT.
  /// Returns an opaque URI or null if cancelled.
  Future<String?> pickExportFile({
    required String suggestedName,
    required String mimeType,
  });

  /// Copies the plaintext file at [sourcePath] to [destinationUri].
  Future<void> copyFileToUri({
    required String sourcePath,
    required String destinationUri,
  });
}

enum ExportOutcome { saved, cancelled, failed }

/// Exports a decrypted copy of one vault item (photo, video, or note) to a
/// user-chosen SAF location. The vault copy stays encrypted and untouched.
class ExportService {
  final ExportPlatform platform;
  final Directory tempDir;
  final DateTime Function() clock;

  ExportService({
    required this.platform,
    required this.tempDir,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  Future<ExportOutcome> exportItem({
    required BlobStore blobStore,
    required VaultItem item,
  }) async {
    final ext = exportExtensionFor(item);
    final mime = exportMimeFor(item, ext);
    final suggestedName = '${_baseName(item)}.$ext';
    final temp = File(
      p.join(
        tempDir.path,
        'export_${clock().microsecondsSinceEpoch}_${item.id}.$ext',
      ),
    );
    try {
      if (!await tempDir.exists()) {
        await tempDir.create(recursive: true);
      }
      // Decrypt through the chunked BlobStore path so large videos don't need
      // to fit in memory. The plaintext temp file is always removed below.
      await blobStore.decryptToFile(item: item, destination: temp);
      final destinationUri = await platform.pickExportFile(
        suggestedName: suggestedName,
        mimeType: mime,
      );
      if (destinationUri == null) return ExportOutcome.cancelled;
      await platform.copyFileToUri(
        sourcePath: temp.path,
        destinationUri: destinationUri,
      );
      return ExportOutcome.saved;
    } catch (_) {
      return ExportOutcome.failed;
    } finally {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {
        // Best effort; sweep of the temp dir happens on lock/unlock/start.
      }
    }
  }

  static const _allowedExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
    'heic',
    'heif',
    'avif',
    'mp4',
    'm4v',
    'webm',
    'mov',
    'mkv',
    '3gp',
    '3g2',
    'ts',
  };

  static const _mimeByExtension = <String, String>{
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'gif': 'image/gif',
    'bmp': 'image/bmp',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'avif': 'image/avif',
    'mp4': 'video/mp4',
    'm4v': 'video/mp4',
    'webm': 'video/webm',
    'mov': 'video/quicktime',
    'mkv': 'video/x-matroska',
    '3gp': 'video/3gpp',
    '3g2': 'video/3gpp2',
    'ts': 'video/mp2t',
  };

  /// File extension used for an exported copy.
  static String exportExtensionFor(VaultItem item) {
    if (item.kind == ItemKind.note) return 'txt';
    final titleExt = _titleExtension(item.title);
    if (titleExt != null) return titleExt;
    final mime = item.mimeType?.toLowerCase().trim() ?? '';
    for (final entry in _mimeByExtension.entries) {
      if (entry.value == mime) return entry.key;
    }
    return item.kind == ItemKind.video ? 'mp4' : 'jpg';
  }

  /// MIME type handed to Android's document picker.
  static String exportMimeFor(VaultItem item, String extension) {
    if (item.kind == ItemKind.note) return 'text/plain';
    final mime = item.mimeType?.trim();
    if (mime != null && mime.isNotEmpty) return mime;
    return _mimeByExtension[extension] ?? 'application/octet-stream';
  }

  static String _baseName(VaultItem item) {
    var base = item.title.trim();
    if (item.kind != ItemKind.note) {
      final titleExt = _titleExtension(base);
      if (titleExt != null) {
        base = base.substring(0, base.length - titleExt.length - 1);
      }
    }
    base = base.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_');
    base = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    base = base.replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (base.isEmpty) {
      base = switch (item.kind) {
        ItemKind.photo => 'photo',
        ItemKind.video => 'video',
        ItemKind.note => 'note',
      };
    }
    if (base.length > 80) base = base.substring(0, 80).trim();
    return base;
  }

  static String? _titleExtension(String title) {
    final dot = title.lastIndexOf('.');
    if (dot <= 0 || dot >= title.length - 1) return null;
    final ext = title.substring(dot + 1).toLowerCase();
    return _allowedExtensions.contains(ext) ? ext : null;
  }
}
