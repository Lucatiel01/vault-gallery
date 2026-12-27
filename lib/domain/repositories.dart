import 'dart:typed_data';

import 'gallery_query.dart';
import 'models.dart';

/// Storage contract for the encrypted vault database. Implemented by the
/// drift/SQLCipher repository; faked in unit tests.
abstract class VaultRepository {
  Future<T> transaction<T>(Future<T> Function() action);

  // Items
  Future<void> insertItem(VaultItem item);
  Future<void> updateItem(VaultItem item);
  Future<VaultItem?> getItem(String id);

  /// Finds an existing item (active or trashed) with the same plaintext hash,
  /// used for duplicate detection during import.
  Future<VaultItem?> findItemBySha256(Uint8List sha256);

  Future<List<VaultItem>> listActiveItems();

  /// Active notes only (used for note-body search without loading media).
  Future<List<VaultItem>> listActiveNoteItems();

  /// Server-side (SQL) search + filter + sort + pagination for the timeline.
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
  });

  Future<List<VaultItem>> listTrashItems();
  Future<List<VaultItem>> listExpiredTrash(int cutoffMs);
  Future<void> setFavorite(String id, bool isFavorite);
  Future<void> setTrashedAt(String id, int? trashedAtMs);
  Future<void> deleteItemRow(String id);

  // Albums
  Future<List<Album>> listAlbums();
  Future<Album?> getAlbum(String id);
  Future<void> upsertAlbum(Album album);
  Future<void> deleteAlbum(String id);
  Future<List<VaultItem>> listAlbumItems(String albumId);
  Future<Set<String>> albumIdsForItem(String itemId);
  Future<void> addToAlbum(
    String albumId,
    String itemId, {
    required int addedAtMs,
  });
  Future<void> removeFromAlbum(String albumId, String itemId);

  // Import jobs
  Future<void> insertImportJob(ImportJob job);
  Future<void> updateImportJob(ImportJob job);
  Future<ImportJob?> getImportJob(String id);
  Future<List<ImportJob>> listOpenImportJobs();

  // Settings (stored inside the encrypted DB)
  Future<String?> getSetting(String key);
  Future<void> setSetting(String key, String value);

  /// Flush the WAL and vacuum free pages so deleted rows/keys do not linger.
  Future<void> compactAfterDelete();
}

/// Key material + paths required to read/write blobs for one unlocked vault.
class VaultBlobContext {
  final String folderPath;
  final Uint8List vaultId;
  final Uint8List masterKey;

  const VaultBlobContext({
    required this.folderPath,
    required this.vaultId,
    required this.masterKey,
  });
}
