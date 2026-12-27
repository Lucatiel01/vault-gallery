import 'dart:io';
import 'dart:typed_data';

import 'package:photo_manager/photo_manager.dart';

import '../domain/media_source.dart';
import '../domain/models.dart';

/// [MediaSource] backed by the device gallery through photo_manager.
class PhotoManagerMediaSource implements MediaSource {
  @override
  Future<SourceAsset?> getAsset(String id) async {
    final entity = await AssetEntity.fromId(id);
    if (entity == null) return null;
    return describeAsset(entity);
  }

  /// Converts a gallery entity into [SourceAsset] metadata (size from file).
  Future<SourceAsset?> describeAsset(AssetEntity entity) async {
    final kind = _kindFor(entity.type);
    if (kind == null) return null;

    var sizeBytes = 0;
    try {
      final file = await entity.originFile ?? await entity.file;
      if (file != null) sizeBytes = await file.length();
    } catch (_) {
      sizeBytes = 0;
    }

    String? mime;
    try {
      mime = await entity.mimeTypeAsync;
    } catch (_) {
      mime = null;
    }

    final rawTitle = entity.title?.trim();
    final title =
        (rawTitle == null || rawTitle.isEmpty)
            ? (kind == ItemKind.video ? 'Video' : 'Photo')
            : rawTitle;

    return SourceAsset(
      id: entity.id,
      kind: kind,
      title: title,
      mimeType: mime,
      width: entity.orientatedWidth,
      height: entity.orientatedHeight,
      durationMs: kind == ItemKind.video ? entity.duration * 1000 : null,
      sizeBytes: sizeBytes,
      takenAtMs: entity.createDateTime.millisecondsSinceEpoch,
      modifiedAtMs: entity.modifiedDateTime.millisecondsSinceEpoch,
    );
  }

  ItemKind? _kindFor(AssetType type) {
    switch (type) {
      case AssetType.image:
        return ItemKind.photo;
      case AssetType.video:
        return ItemKind.video;
      default:
        return null;
    }
  }

  @override
  Future<File?> getOriginalFile(SourceAsset asset) async {
    final entity = await AssetEntity.fromId(asset.id);
    if (entity == null) return null;
    try {
      return await entity.originFile ?? await entity.file;
    } catch (_) {
      try {
        return await entity.file;
      } catch (_) {
        return null;
      }
    }
  }

  @override
  Future<Uint8List?> getThumbnail(
    SourceAsset asset, {
    int width = 320,
    int height = 320,
  }) async {
    final entity = await AssetEntity.fromId(asset.id);
    if (entity == null) return null;
    try {
      return await entity.thumbnailDataWithSize(
        ThumbnailSize(width, height),
        quality: 80,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DeleteOutcome> requestDeletion(SourceAsset asset) async {
    final results = await requestDeletionBatch([asset]);
    return results[asset.id] ?? DeleteOutcome.error;
  }

  @override
  Future<Map<String, DeleteOutcome>> requestDeletionBatch(
    List<SourceAsset> assets,
  ) async {
    if (assets.isEmpty) return const {};
    final ids = [for (final asset in assets) asset.id];
    var failed = false;
    try {
      // One call -> one MediaStore.createDeleteRequest dialog for all ids on
      // Android 11+ (photo_manager groups the URIs into a single request).
      await PhotoManager.editor.deleteWithIds(ids);
    } catch (_) {
      failed = true;
    }
    final outcomes = <String, DeleteOutcome>{};
    for (final id in ids) {
      final stillThere = await _exists(id);
      if (failed) {
        outcomes[id] =
            stillThere ? DeleteOutcome.error : DeleteOutcome.sourceMissing;
      } else {
        outcomes[id] =
            stillThere ? DeleteOutcome.denied : DeleteOutcome.deleted;
      }
    }
    return outcomes;
  }

  Future<bool> _exists(String id) async {
    try {
      final entity = await AssetEntity.fromId(id);
      return entity != null;
    } catch (_) {
      return false;
    }
  }
}
