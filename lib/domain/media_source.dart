import 'dart:io';
import 'dart:typed_data';

import 'models.dart';

/// Adapter around the device gallery (MediaStore via photo_manager).
///
/// Only photos and videos are imported. Documents are out of scope for v1.
abstract class MediaSource {
  /// Looks up the original asset metadata. Returns null if it no longer exists.
  Future<SourceAsset?> getAsset(String id);

  /// Returns a readable handle to the original media file, or null.
  Future<File?> getOriginalFile(SourceAsset asset);

  /// Returns small thumbnail bytes (JPEG/PNG) for the asset, or null.
  Future<Uint8List?> getThumbnail(
    SourceAsset asset, {
    int width = 320,
    int height = 320,
  });

  /// Requests deletion of the original through the platform (system dialog on
  /// Android 11+). Must report the real outcome.
  Future<DeleteOutcome> requestDeletion(SourceAsset asset);

  /// Requests deletion of several originals in one platform operation so the
  /// system confirmation is shown once for the whole batch where supported.
  /// Returns the outcome for each asset keyed by its id. Default implementation
  /// falls back to one request per asset.
  Future<Map<String, DeleteOutcome>> requestDeletionBatch(
    List<SourceAsset> assets,
  ) async {
    final outcomes = <String, DeleteOutcome>{};
    for (final asset in assets) {
      try {
        outcomes[asset.id] = await requestDeletion(asset);
      } catch (_) {
        outcomes[asset.id] = DeleteOutcome.error;
      }
    }
    return outcomes;
  }
}
