import 'package:drift/drift.dart';

import '../../domain/gallery_query.dart';
import '../../domain/models.dart';
import '../../domain/repositories.dart';
import 'app_database.dart';

String _sqlStringLiteral(String value) => "'${value.replaceAll("'", "''")}'";

/// Drift + SQLCipher implementation of [VaultRepository].
class DriftVaultRepository implements VaultRepository {
  final AppDatabase db;

  DriftVaultRepository(this.db);

  @override
  Future<T> transaction<T>(Future<T> Function() action) =>
      db.transaction(action);

  // ---------------------------------------------------------------------------
  // Items
  // ---------------------------------------------------------------------------

  VaultItem _mapItem(ItemRow row) {
    return VaultItem(
      id: row.id,
      kind: ItemKind.fromDb(row.kind),
      title: row.title,
      mimeType: row.mimeType,
      sizeBytes: row.sizeBytes,
      sha256: row.sha256,
      width: row.width,
      height: row.height,
      durationMs: row.durationMs,
      takenAtMs: row.takenAt,
      importedAtMs: row.importedAt,
      isFavorite: row.isFavorite,
      trashedAtMs: row.trashedAt,
      fileKeyWrapped: row.fileKeyWrapped,
      blobFile: row.blobFile,
      thumbFile: row.thumbFile,
      pinned: row.pinned,
      updatedAtMs: row.updatedAt,
    );
  }

  @override
  Future<void> insertItem(VaultItem item) async {
    await db
        .into(db.items)
        .insert(
          ItemsCompanion.insert(
            id: item.id,
            kind: item.kind.dbValue,
            title: item.title,
            mimeType: Value(item.mimeType),
            sizeBytes: item.sizeBytes,
            sha256: item.sha256,
            width: Value(item.width),
            height: Value(item.height),
            durationMs: Value(item.durationMs),
            takenAt: Value(item.takenAtMs),
            importedAt: item.importedAtMs,
            isFavorite: Value(item.isFavorite),
            trashedAt: Value(item.trashedAtMs),
            fileKeyWrapped: item.fileKeyWrapped,
            blobFile: item.blobFile,
            thumbFile: Value(item.thumbFile),
            pinned: Value(item.pinned),
            updatedAt: Value(item.updatedAtMs),
          ),
        );
  }

  @override
  Future<void> updateItem(VaultItem item) async {
    await (db.update(db.items)..where((t) => t.id.equals(item.id))).write(
      ItemsCompanion(
        kind: Value(item.kind.dbValue),
        title: Value(item.title),
        mimeType: Value(item.mimeType),
        sizeBytes: Value(item.sizeBytes),
        sha256: Value(item.sha256),
        width: Value(item.width),
        height: Value(item.height),
        durationMs: Value(item.durationMs),
        takenAt: Value(item.takenAtMs),
        importedAt: Value(item.importedAtMs),
        isFavorite: Value(item.isFavorite),
        trashedAt: Value(item.trashedAtMs),
        fileKeyWrapped: Value(item.fileKeyWrapped),
        blobFile: Value(item.blobFile),
        thumbFile: Value(item.thumbFile),
        pinned: Value(item.pinned),
        updatedAt: Value(item.updatedAtMs),
      ),
    );
  }

  @override
  Future<VaultItem?> getItem(String id) async {
    final row =
        await (db.select(db.items)
          ..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _mapItem(row);
  }

  @override
  Future<VaultItem?> findItemBySha256(Uint8List sha256) async {
    final row =
        await (db.select(db.items)
              ..where((t) => t.sha256.equals(sha256))
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _mapItem(row);
  }

  @override
  Future<List<VaultItem>> listActiveItems() async {
    final rows =
        await (db.select(db.items)
              ..where((t) => t.trashedAt.isNull())
              ..orderBy([(t) => OrderingTerm.desc(t.importedAt)]))
            .get();
    return rows.map(_mapItem).toList();
  }

  @override
  Future<List<VaultItem>> listActiveNoteItems() async {
    final rows =
        await (db.select(db.items)..where(
          (t) => t.trashedAt.isNull() & t.kind.equals(ItemKind.note.name),
        )).get();
    return rows.map(_mapItem).toList();
  }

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
    if (kinds.isEmpty || limit <= 0) return const [];
    final t = db.items;
    Expression<bool> condition =
        t.trashedAt.isNull() & t.kind.isIn(kinds.map((k) => k.name).toList());
    if (favoritesOnly) {
      condition = condition & t.isFavorite.equals(true);
    }
    const effectiveDateSql = 'COALESCE(taken_at, imported_at)';
    final effectiveDate = CustomExpression<int>(effectiveDateSql);
    if (startMs != null) {
      condition = condition & effectiveDate.isBiggerOrEqualValue(startMs);
    }
    if (endMs != null) {
      condition = condition & effectiveDate.isSmallerOrEqualValue(endMs);
    }
    final needle = queryText.trim();
    if (needle.isNotEmpty) {
      Expression<bool> textCond = CustomExpression<bool>(
        'vg_contains(title, ${_sqlStringLiteral(needle)})',
      );
      if (searchNoteBodies && matchedNoteBodyIds.isNotEmpty) {
        textCond =
            textCond |
            (t.kind.equals(ItemKind.note.name) & t.id.isIn(matchedNoteBodyIds));
      }
      condition = condition & textCond;
    }

    final terms = <OrderingTerm>[];
    switch (sort) {
      case GallerySort.takenNewest:
        terms.add(OrderingTerm.desc(effectiveDate));
      case GallerySort.takenOldest:
        terms.add(OrderingTerm.asc(effectiveDate));
      case GallerySort.importedNewest:
        terms.add(OrderingTerm.desc(t.importedAt));
      case GallerySort.importedOldest:
        terms.add(OrderingTerm.asc(t.importedAt));
      case GallerySort.nameAsc:
        terms.add(
          OrderingTerm.asc(CustomExpression<String>('vg_lower(title)')),
        );
      case GallerySort.nameDesc:
        terms.add(
          OrderingTerm.desc(CustomExpression<String>('vg_lower(title)')),
        );
      case GallerySort.sizeLargest:
        terms.add(OrderingTerm.desc(t.sizeBytes));
      case GallerySort.sizeSmallest:
        terms.add(OrderingTerm.asc(t.sizeBytes));
      case GallerySort.durationLongest:
        terms.add(OrderingTerm.desc(t.durationMs));
    }
    if (sort == GallerySort.nameAsc || sort == GallerySort.nameDesc) {
      terms.add(OrderingTerm.asc(t.id));
    } else {
      terms.add(OrderingTerm.asc(CustomExpression<String>('vg_lower(title)')));
      terms.add(OrderingTerm.asc(t.title));
      terms.add(OrderingTerm.asc(t.id));
    }

    final rows =
        await (db.select(t)
              ..where((_) => condition)
              ..orderBy([for (final term in terms) (t) => term])
              ..limit(limit, offset: offset))
            .get();
    return rows.map(_mapItem).toList();
  }

  @override
  Future<List<VaultItem>> listTrashItems() async {
    final rows =
        await (db.select(db.items)
              ..where((t) => t.trashedAt.isNotNull())
              ..orderBy([(t) => OrderingTerm.desc(t.trashedAt)]))
            .get();
    return rows.map(_mapItem).toList();
  }

  @override
  Future<List<VaultItem>> listExpiredTrash(int cutoffMs) async {
    final rows =
        await (db.select(db.items)..where(
          (t) =>
              t.trashedAt.isNotNull() &
              t.trashedAt.isSmallerThanValue(cutoffMs),
        )).get();
    return rows.map(_mapItem).toList();
  }

  @override
  Future<void> setFavorite(String id, bool isFavorite) async {
    await (db.update(db.items)..where(
      (t) => t.id.equals(id),
    )).write(ItemsCompanion(isFavorite: Value(isFavorite)));
  }

  @override
  Future<void> setTrashedAt(String id, int? trashedAtMs) async {
    await (db.update(db.items)..where(
      (t) => t.id.equals(id),
    )).write(ItemsCompanion(trashedAt: Value(trashedAtMs)));
  }

  @override
  Future<void> deleteItemRow(String id) async {
    // `import_jobs.item_id` references `items.id` without an ON DELETE action,
    // so foreign_keys=ON would reject deleting imported items (including
    // permanent trash purge). Clear those references atomically first; the
    // job rows are kept as history.
    await db.transaction(() async {
      await (db.update(db.importJobs)..where(
        (t) => t.itemId.equals(id),
      )).write(const ImportJobsCompanion(itemId: Value(null)));
      await (db.update(db.albums)..where(
        (t) => t.coverItemId.equals(id),
      )).write(const AlbumsCompanion(coverItemId: Value(null)));
      await (db.delete(db.items)..where((t) => t.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Albums
  // ---------------------------------------------------------------------------

  Album _mapAlbum(AlbumRow row) => Album(
    id: row.id,
    name: row.name,
    coverItemId: row.coverItemId,
    createdAtMs: row.createdAt,
    updatedAtMs: row.updatedAt,
  );

  @override
  Future<List<Album>> listAlbums() async {
    final rows =
        await (db.select(db.albums)
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])).get();
    return rows.map(_mapAlbum).toList();
  }

  @override
  Future<Album?> getAlbum(String id) async {
    final row =
        await (db.select(db.albums)
          ..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _mapAlbum(row);
  }

  @override
  Future<void> upsertAlbum(Album album) async {
    await db
        .into(db.albums)
        .insertOnConflictUpdate(
          AlbumsCompanion.insert(
            id: album.id,
            name: album.name,
            coverItemId: Value(album.coverItemId),
            createdAt: album.createdAtMs,
            updatedAt: album.updatedAtMs,
          ),
        );
  }

  @override
  Future<void> deleteAlbum(String id) async {
    await (db.delete(db.albums)..where((t) => t.id.equals(id))).go();
  }

  @override
  Future<List<VaultItem>> listAlbumItems(String albumId) async {
    final query =
        db.select(db.albumItems).join([
            innerJoin(db.items, db.items.id.equalsExp(db.albumItems.itemId)),
          ])
          ..where(db.albumItems.albumId.equals(albumId))
          ..orderBy([
            OrderingTerm.asc(db.albumItems.position),
            OrderingTerm.asc(db.albumItems.addedAt),
          ]);
    final rows = await query.get();
    return rows.map((r) => _mapItem(r.readTable(db.items))).toList();
  }

  @override
  Future<Set<String>> albumIdsForItem(String itemId) async {
    final rows =
        await (db.select(db.albumItems)
          ..where((t) => t.itemId.equals(itemId))).get();
    return rows.map((r) => r.albumId).toSet();
  }

  @override
  Future<void> addToAlbum(
    String albumId,
    String itemId, {
    required int addedAtMs,
  }) async {
    final existing =
        await (db.select(db.albumItems)..where(
          (t) => t.albumId.equals(albumId) & t.itemId.equals(itemId),
        )).getSingleOrNull();
    if (existing != null) return;
    await db
        .into(db.albumItems)
        .insert(
          AlbumItemsCompanion.insert(
            albumId: albumId,
            itemId: itemId,
            addedAt: addedAtMs,
          ),
        );
    final album = await getAlbum(albumId);
    if (album != null) {
      await upsertAlbum(
        album.copyWith(
          coverItemId: album.coverItemId ?? itemId,
          updatedAtMs: addedAtMs,
        ),
      );
    }
  }

  @override
  Future<void> removeFromAlbum(String albumId, String itemId) async {
    await (db.delete(db.albumItems)
      ..where((t) => t.albumId.equals(albumId) & t.itemId.equals(itemId))).go();
    // Keep the album cover pointing at an item that is still in the album.
    final album = await getAlbum(albumId);
    if (album != null && album.coverItemId == itemId) {
      final remaining =
          await (db.select(db.albumItems)
                ..where((t) => t.albumId.equals(albumId))
                ..orderBy([(t) => OrderingTerm.asc(t.addedAt)])
                ..limit(1))
              .get();
      final newCover = remaining.isEmpty ? null : remaining.first.itemId;
      await upsertAlbum(
        album.copyWith(coverItemId: newCover, clearCover: newCover == null),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Import jobs
  // ---------------------------------------------------------------------------

  ImportJob _mapJob(ImportJobRow row) => ImportJob(
    id: row.id,
    sourceMediaId: row.sourceMediaId,
    itemId: row.itemId,
    state: ImportJobState.fromDb(row.state),
    attempts: row.attempts,
    sourceSize: row.sourceSize,
    sourceModifiedAtMs: row.sourceModifiedAt,
    lastError: row.lastError,
    createdAtMs: row.createdAt,
    updatedAtMs: row.updatedAt,
  );

  @override
  Future<void> insertImportJob(ImportJob job) async {
    await db
        .into(db.importJobs)
        .insert(
          ImportJobsCompanion.insert(
            id: job.id,
            sourceMediaId: job.sourceMediaId,
            itemId: Value(job.itemId),
            state: job.state.dbValue,
            attempts: Value(job.attempts),
            sourceSize: Value(job.sourceSize),
            sourceModifiedAt: Value(job.sourceModifiedAtMs),
            lastError: Value(job.lastError),
            createdAt: job.createdAtMs,
            updatedAt: job.updatedAtMs,
          ),
        );
  }

  @override
  Future<void> updateImportJob(ImportJob job) async {
    await (db.update(db.importJobs)..where((t) => t.id.equals(job.id))).write(
      ImportJobsCompanion(
        sourceMediaId: Value(job.sourceMediaId),
        itemId: Value(job.itemId),
        state: Value(job.state.dbValue),
        attempts: Value(job.attempts),
        sourceSize: Value(job.sourceSize),
        sourceModifiedAt: Value(job.sourceModifiedAtMs),
        lastError: Value(job.lastError),
        createdAt: Value(job.createdAtMs),
        updatedAt: Value(job.updatedAtMs),
      ),
    );
  }

  @override
  Future<ImportJob?> getImportJob(String id) async {
    final row =
        await (db.select(db.importJobs)
          ..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _mapJob(row);
  }

  @override
  Future<List<ImportJob>> listOpenImportJobs() async {
    final terminal =
        ImportJobState.values
            .where((s) => s.isTerminal)
            .map((s) => s.dbValue)
            .toList();
    final rows =
        await (db.select(db.importJobs)
              ..where((t) => t.state.isNotIn(terminal))
              ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
            .get();
    return rows.map(_mapJob).toList();
  }

  // ---------------------------------------------------------------------------
  // Settings
  // ---------------------------------------------------------------------------

  @override
  Future<String?> getSetting(String key) async {
    final row =
        await (db.select(db.settings)
          ..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  @override
  Future<void> setSetting(String key, String value) async {
    await db
        .into(db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(key: key, value: value),
        );
  }

  @override
  Future<void> compactAfterDelete() async {
    await db.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
    await db.customStatement('PRAGMA incremental_vacuum');
  }
}
