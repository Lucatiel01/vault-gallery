import 'dart:io';

import '../data/vault_store.dart';
import 'repositories.dart';

/// Encrypted storage usage breakdown for the currently unlocked vault.
class StorageStats {
  final int originalsBytes;
  final int thumbnailsBytes;
  final int trashBytes;
  final int databaseBytes;
  final int tempBytes;

  const StorageStats({
    required this.originalsBytes,
    required this.thumbnailsBytes,
    required this.trashBytes,
    required this.databaseBytes,
    required this.tempBytes,
  });

  int get totalBytes =>
      originalsBytes + thumbnailsBytes + trashBytes + databaseBytes + tempBytes;
}

/// Measures the vault folder + temporary video directory. Originals and
/// thumbnails exclude files belonging to trashed items (reported as Trash).
Future<StorageStats> computeStorageStats({
  required VaultRepository repository,
  required VaultLocation location,
  required Directory videoTempDir,
}) async {
  Future<int> fileLen(File file) async {
    try {
      if (!await file.exists()) return 0;
      return await file.length();
    } catch (_) {
      return 0;
    }
  }

  Future<int> dirSize(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {
            // File disappeared while walking; ignore.
          }
        }
      }
    } catch (_) {
      // Best effort.
    }
    return total;
  }

  final trash = await repository.listTrashItems();
  final blobsTotal = await dirSize(location.blobsDir);
  final thumbsTotal = await dirSize(location.thumbsDir);

  var trashBlobBytes = 0;
  var trashThumbBytes = 0;
  for (final item in trash) {
    trashBlobBytes += await fileLen(location.blobFile(item.blobFile));
    final thumb = item.thumbFile;
    if (thumb != null) {
      trashThumbBytes += await fileLen(location.thumbFile(thumb));
    }
  }

  final dbBytes =
      await fileLen(location.dbFile) +
      await fileLen(File('${location.dbFile.path}-wal')) +
      await fileLen(File('${location.dbFile.path}-shm'));

  return StorageStats(
    originalsBytes:
        blobsTotal > trashBlobBytes ? blobsTotal - trashBlobBytes : 0,
    thumbnailsBytes:
        thumbsTotal > trashThumbBytes ? thumbsTotal - trashThumbBytes : 0,
    trashBytes: trashBlobBytes + trashThumbBytes,
    databaseBytes: dbBytes,
    tempBytes: await dirSize(videoTempDir),
  );
}
