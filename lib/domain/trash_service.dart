import 'dart:io';

import '../data/blob_store.dart';
import 'models.dart';
import 'repositories.dart';

/// Trash retention, purge, and orphan cleanup.
class TrashService {
  static const Duration retention = Duration(days: 30);

  final VaultRepository repository;
  final BlobStore blobStore;
  final DateTime Function() clock;

  TrashService({
    required this.repository,
    required this.blobStore,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  Future<void> moveToTrash(String itemId) {
    return repository.setTrashedAt(itemId, clock().millisecondsSinceEpoch);
  }

  Future<void> restore(String itemId) {
    return repository.setTrashedAt(itemId, null);
  }

  Future<int> moveManyToTrash(Iterable<String> itemIds) async {
    final ids = itemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    final nowMs = clock().millisecondsSinceEpoch;
    await repository.transaction(() async {
      for (final id in ids) {
        await repository.setTrashedAt(id, nowMs);
      }
    });
    return ids.length;
  }

  Future<int> restoreMany(Iterable<String> itemIds) async {
    final ids = itemIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    await repository.transaction(() async {
      for (final id in ids) {
        await repository.setTrashedAt(id, null);
      }
    });
    return ids.length;
  }

  /// Permanently deletes the given trashed items (row/key first, compact, then
  /// unlink blob files). Active items are ignored.
  Future<int> purgeMany(Iterable<String> itemIds) async {
    final items = <VaultItem>[];
    for (final id in itemIds) {
      final item = await repository.getItem(id);
      if (item != null && item.trashedAtMs != null) items.add(item);
    }
    return _purgeAll(items);
  }

  Future<int> purgeExpired() async {
    final nowMs = clock().millisecondsSinceEpoch;
    final cutoffMs = nowMs - retention.inMilliseconds;
    final expired = await repository.listExpiredTrash(cutoffMs);
    return _purgeAll(expired);
  }

  Future<void> purgeNow(String itemId) async {
    final item = await repository.getItem(itemId);
    if (item == null) return;
    await _purgeAll([item]);
  }

  /// Crypto-shredding order: rows (file keys) deleted and compacted FIRST, then
  /// blob files unlinked. If the app dies in between, the orphan sweep removes
  /// the unreachable ciphertext later.
  Future<int> _purgeAll(List<VaultItem> items) async {
    if (items.isEmpty) return 0;
    // Delete all key rows atomically first, then flush WAL/vacuum once.
    await repository.transaction(() async {
      for (final item in items) {
        await repository.deleteItemRow(item.id);
      }
    });
    await repository.compactAfterDelete();
    for (final item in items) {
      await _safeDelete(item.blobFile, isThumb: false);
      if (item.thumbFile != null) {
        await _safeDelete(item.thumbFile!, isThumb: true);
      }
    }
    return items.length;
  }

  /// Deletes leftover `.part` files and blob files not referenced by any row.
  /// Call at session open before resuming imports.
  Future<int> sweepOrphans() async {
    var removed = await blobStore.sweepPartFiles();

    final active = await repository.listActiveItems();
    final trashed = await repository.listTrashItems();
    final referencedBlobs = <String>{};
    final referencedThumbs = <String>{};
    for (final item in [...active, ...trashed]) {
      referencedBlobs.add(item.blobFile);
      if (item.thumbFile != null) referencedThumbs.add(item.thumbFile!);
    }

    removed += await _sweepDir(blobStore.location.blobsDir, referencedBlobs);
    removed += await _sweepDir(blobStore.location.thumbsDir, referencedThumbs);
    return removed;
  }

  Future<int> _sweepDir(Directory dir, Set<String> keep) async {
    if (!await dir.exists()) return 0;
    var removed = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (keep.contains(name)) continue;
      try {
        await entity.delete();
        removed++;
      } on FileSystemException {
        // Best effort.
      }
    }
    return removed;
  }

  Future<void> _safeDelete(String fileName, {required bool isThumb}) async {
    try {
      await blobStore.deleteBlob(fileName, isThumb: isThumb);
    } catch (_) {
      // Orphan sweep is the backstop.
    }
  }
}
