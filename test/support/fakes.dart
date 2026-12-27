import 'dart:io';
import 'dart:typed_data';

import 'package:vault_gallery/domain/gallery_query.dart';
import 'package:vault_gallery/domain/media_source.dart';
import 'package:vault_gallery/domain/models.dart';
import 'package:vault_gallery/domain/repositories.dart';

/// In-memory [VaultRepository] for unit tests.
class FakeVaultRepository implements VaultRepository {
  final Map<String, VaultItem> items = {};
  final Map<String, Album> albums = {};
  final List<AlbumItemRecord> albumItems = [];
  final Map<String, ImportJob> importJobs = {};
  final Map<String, String> settings = {};
  int compactCalls = 0;

  @override
  Future<T> transaction<T>(Future<T> Function() action) => action();

  @override
  Future<void> insertItem(VaultItem item) async {
    if (items.containsKey(item.id)) {
      throw StateError('duplicate item ${item.id}');
    }
    items[item.id] = item;
  }

  @override
  Future<void> updateItem(VaultItem item) async {
    items[item.id] = item;
  }

  @override
  Future<VaultItem?> getItem(String id) async => items[id];

  @override
  Future<VaultItem?> findItemBySha256(Uint8List sha256) async {
    for (final item in items.values) {
      if (item.sha256.length != sha256.length) continue;
      var same = true;
      for (var i = 0; i < sha256.length; i++) {
        if (item.sha256[i] != sha256[i]) {
          same = false;
          break;
        }
      }
      if (same) return item;
    }
    return null;
  }

  @override
  Future<List<VaultItem>> listActiveItems() async =>
      items.values.where((i) => i.trashedAtMs == null).toList();

  @override
  Future<List<VaultItem>> listActiveNoteItems() async =>
      items.values
          .where((i) => i.trashedAtMs == null && i.kind == ItemKind.note)
          .toList();

  @override
  Future<List<VaultItem>> queryActiveItems({
    required Set<ItemKind> kinds,
    required bool favoritesOnly,
    required int? startMs,
    required int? endMs,
    required String queryText,
    required bool searchNoteBodies,
    required Set<String> matchedNoteBodyIds,
    required GallerySort sort,
    required int limit,
    required int offset,
  }) async {
    final active = items.values
        .where((i) => i.trashedAtMs == null)
        .toList(growable: false);
    final query = GalleryQuery(
      kinds: kinds,
      favoritesOnly: favoritesOnly,
      startMs: startMs,
      endMs: endMs,
      query: queryText,
      searchNoteBodies: searchNoteBodies,
      matchedNoteBodyIds: matchedNoteBodyIds,
    );
    final filtered = sortGalleryItems(query.apply(active), sort);
    if (offset >= filtered.length) return const [];
    return filtered.skip(offset).take(limit).toList(growable: false);
  }

  @override
  Future<List<VaultItem>> listTrashItems() async =>
      items.values.where((i) => i.trashedAtMs != null).toList();

  @override
  Future<List<VaultItem>> listExpiredTrash(int cutoffMs) async =>
      items.values
          .where((i) => i.trashedAtMs != null && i.trashedAtMs! < cutoffMs)
          .toList();

  @override
  Future<void> setFavorite(String id, bool isFavorite) async {
    final item = items[id];
    if (item != null) items[id] = item.copyWith(isFavorite: isFavorite);
  }

  @override
  Future<void> setTrashedAt(String id, int? trashedAtMs) async {
    final item = items[id];
    if (item == null) return;
    items[id] =
        trashedAtMs == null
            ? item.copyWith(clearTrashedAt: true)
            : item.copyWith(trashedAtMs: trashedAtMs);
  }

  @override
  Future<void> deleteItemRow(String id) async {
    items.remove(id);
    albumItems.removeWhere((r) => r.itemId == id);
    for (final album in albums.values.toList()) {
      if (album.coverItemId == id) {
        albums[album.id] = album.copyWith(clearCover: true);
      }
    }
  }

  @override
  Future<List<Album>> listAlbums() async =>
      albums.values.toList()
        ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));

  @override
  Future<Album?> getAlbum(String id) async => albums[id];

  @override
  Future<void> upsertAlbum(Album album) async {
    albums[album.id] = album;
  }

  @override
  Future<void> deleteAlbum(String id) async {
    albums.remove(id);
    albumItems.removeWhere((r) => r.albumId == id);
  }

  @override
  Future<List<VaultItem>> listAlbumItems(String albumId) async {
    final rows =
        albumItems.where((r) => r.albumId == albumId).toList()
          ..sort((a, b) => a.addedAtMs.compareTo(b.addedAtMs));
    return [
      for (final r in rows)
        if (items[r.itemId] != null) items[r.itemId]!,
    ];
  }

  @override
  Future<Set<String>> albumIdsForItem(String itemId) async =>
      albumItems.where((r) => r.itemId == itemId).map((r) => r.albumId).toSet();

  @override
  Future<void> addToAlbum(
    String albumId,
    String itemId, {
    required int addedAtMs,
  }) async {
    final exists = albumItems.any(
      (r) => r.albumId == albumId && r.itemId == itemId,
    );
    if (!exists) {
      albumItems.add(
        AlbumItemRecord(albumId: albumId, itemId: itemId, addedAtMs: addedAtMs),
      );
    }
    final album = albums[albumId];
    if (album != null) {
      albums[albumId] = album.copyWith(
        coverItemId: album.coverItemId ?? itemId,
        updatedAtMs: addedAtMs,
      );
    }
  }

  @override
  Future<void> removeFromAlbum(String albumId, String itemId) async {
    albumItems.removeWhere((r) => r.albumId == albumId && r.itemId == itemId);
    final album = albums[albumId];
    if (album != null && album.coverItemId == itemId) {
      final remaining =
          albumItems.where((r) => r.albumId == albumId).toList()
            ..sort((a, b) => a.addedAtMs.compareTo(b.addedAtMs));
      final newCover = remaining.isEmpty ? null : remaining.first.itemId;
      albums[albumId] = album.copyWith(
        coverItemId: newCover,
        clearCover: newCover == null,
      );
    }
  }

  @override
  Future<void> insertImportJob(ImportJob job) async {
    importJobs[job.id] = job;
  }

  @override
  Future<void> updateImportJob(ImportJob job) async {
    importJobs[job.id] = job;
  }

  @override
  Future<ImportJob?> getImportJob(String id) async => importJobs[id];

  @override
  Future<List<ImportJob>> listOpenImportJobs() async {
    final open =
        importJobs.values.where((j) => !j.state.isTerminal).toList()
          ..sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return open;
  }

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<void> compactAfterDelete() async {
    compactCalls++;
  }
}

class AlbumItemRecord {
  final String albumId;
  final String itemId;
  final int addedAtMs;

  const AlbumItemRecord({
    required this.albumId,
    required this.itemId,
    required this.addedAtMs,
  });
}

class FakeAsset {
  SourceAsset asset;
  File? file;
  Uint8List? thumbnail;

  FakeAsset({required this.asset, this.file, this.thumbnail});
}

/// Configurable in-memory device gallery.
class FakeMediaSource implements MediaSource {
  final Map<String, FakeAsset> assets = {};
  bool vanishOnDeleteCheck = false;
  bool failGetOriginal = false;
  DeleteOutcome deletionOutcome = DeleteOutcome.deleted;
  int requestDeletionCalls = 0;
  final List<List<String>> deletionBatches = [];

  /// When set, [getAsset] returns this metadata instead of the stored asset
  /// (simulates the MediaStore entry changing after import).
  SourceAsset? getAssetOverride;

  @override
  Future<SourceAsset?> getAsset(String id) async {
    if (vanishOnDeleteCheck) return null;
    final asset = assets[id]?.asset;
    if (asset == null) return null;
    return getAssetOverride ?? asset;
  }

  @override
  Future<File?> getOriginalFile(SourceAsset asset) async {
    if (failGetOriginal) return null;
    return assets[asset.id]?.file;
  }

  @override
  Future<Uint8List?> getThumbnail(
    SourceAsset asset, {
    int width = 320,
    int height = 320,
  }) async {
    return assets[asset.id]?.thumbnail;
  }

  @override
  Future<DeleteOutcome> requestDeletion(SourceAsset asset) async {
    final results = await requestDeletionBatch([asset]);
    return results[asset.id] ?? DeleteOutcome.error;
  }

  @override
  Future<Map<String, DeleteOutcome>> requestDeletionBatch(
    List<SourceAsset> sources,
  ) async {
    requestDeletionCalls++;
    deletionBatches.add([for (final source in sources) source.id]);
    final outcomes = <String, DeleteOutcome>{};
    for (final source in sources) {
      switch (deletionOutcome) {
        case DeleteOutcome.deleted:
          final entry = assets.remove(source.id);
          if (entry?.file != null && await entry!.file!.exists()) {
            await entry.file!.delete();
          }
          outcomes[source.id] = DeleteOutcome.deleted;
        case DeleteOutcome.sourceMissing:
          assets.remove(source.id);
          outcomes[source.id] = DeleteOutcome.sourceMissing;
        case DeleteOutcome.denied:
          outcomes[source.id] = DeleteOutcome.denied;
        case DeleteOutcome.mismatch:
          outcomes[source.id] = DeleteOutcome.mismatch;
        case DeleteOutcome.error:
          outcomes[source.id] = DeleteOutcome.error;
      }
    }
    return outcomes;
  }
}
