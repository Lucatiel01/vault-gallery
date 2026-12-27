import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:sqlite3/open.dart';
import 'package:vault_gallery/data/db/app_database.dart';
import 'package:vault_gallery/data/db/drift_vault_repository.dart';
import 'package:vault_gallery/data/db/sql_functions.dart';
import 'package:vault_gallery/domain/gallery_query.dart';
import 'package:vault_gallery/domain/models.dart';

/// Exercises the real Drift/SQL layer using the SQLite library shipped with
/// Windows. (On Android, the same queries run against SQLCipher.)
void main() {
  setUpAll(() {
    if (Platform.isWindows) {
      open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open('winsqlite3.dll'),
      );
    }
  });

  late AppDatabase db;
  late DriftVaultRepository repo;

  setUp(() async {
    db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute('PRAGMA foreign_keys = ON;');
          registerVaultSqlFunctions(raw);
        },
      ),
    );
    repo = DriftVaultRepository(db);
    await db.customSelect('SELECT 1').get();
  });

  tearDown(() async {
    await db.close();
  });

  VaultItem makeItem(
    String id, {
    ItemKind kind = ItemKind.photo,
    int? takenAt,
    int importedAt = 1000,
    bool favorite = false,
    int? trashedAt,
    String? thumb,
    int size = 123,
  }) {
    return VaultItem(
      id: id,
      kind: kind,
      title: 'Title $id',
      mimeType:
          kind == ItemKind.note ? 'text/plain; charset=utf-8' : 'image/jpeg',
      sizeBytes: size,
      sha256: Uint8List.fromList(List.filled(32, id.hashCode & 0xFF)),
      width: kind == ItemKind.note ? null : 100,
      height: kind == ItemKind.note ? null : 200,
      durationMs: kind == ItemKind.video ? 5000 : null,
      takenAtMs: takenAt,
      importedAtMs: importedAt,
      isFavorite: favorite,
      trashedAtMs: trashedAt,
      fileKeyWrapped: Uint8List.fromList(List.filled(60, 7)),
      blobFile: 'blob-$id.enc',
      thumbFile: thumb ?? 'thumb-$id.enc',
    );
  }

  group('items', () {
    test('insert, get, list and full update round trip', () async {
      final item = makeItem(
        'a',
        takenAt: 555,
        favorite: true,
        kind: ItemKind.video,
        size: 999,
      );
      await repo.insertItem(item);

      final loaded = (await repo.getItem('a'))!;
      expect(loaded.id, item.id);
      expect(loaded.kind, ItemKind.video);
      expect(loaded.title, item.title);
      expect(loaded.mimeType, item.mimeType);
      expect(loaded.sizeBytes, 999);
      expect(loaded.sha256, item.sha256);
      expect(loaded.width, 100);
      expect(loaded.height, 200);
      expect(loaded.durationMs, 5000);
      expect(loaded.takenAtMs, 555);
      expect(loaded.importedAtMs, 1000);
      expect(loaded.isFavorite, isTrue);
      expect(loaded.trashedAtMs, isNull);
      expect(loaded.fileKeyWrapped, item.fileKeyWrapped);
      expect(loaded.blobFile, item.blobFile);
      expect(loaded.thumbFile, item.thumbFile);

      final updated = loaded.copyWith(
        title: 'Renamed',
        isFavorite: false,
        trashedAtMs: 2222,
        thumbFile: 'new-thumb.enc',
      );
      await repo.updateItem(updated);
      final reloaded = (await repo.getItem('a'))!;
      expect(reloaded.title, 'Renamed');
      expect(reloaded.isFavorite, isFalse);
      expect(reloaded.trashedAtMs, 2222);
      expect(reloaded.thumbFile, 'new-thumb.enc');

      final restored = reloaded.copyWith(
        clearTrashedAt: true,
        clearThumbFile: true,
      );
      await repo.updateItem(restored);
      final finalItem = (await repo.getItem('a'))!;
      expect(finalItem.trashedAtMs, isNull);
      expect(finalItem.thumbFile, isNull);
    });

    test('missing item returns null', () async {
      expect(await repo.getItem('nope'), isNull);
    });

    test(
      'findItemBySha256 matches content hash including trashed items',
      () async {
        final sha1 = Uint8List.fromList(List.filled(32, 1));
        final sha2 = Uint8List.fromList(List.filled(32, 2));
        final sha3 = Uint8List.fromList(List.filled(32, 3));
        final item1 = makeItem('s1').copyWith(sha256: sha1);
        final item2 = makeItem('s2').copyWith(sha256: sha2);
        await repo.insertItem(item1);
        await repo.insertItem(item2);

        expect((await repo.findItemBySha256(sha1))?.id, 's1');
        expect((await repo.findItemBySha256(sha2))?.id, 's2');
        expect(await repo.findItemBySha256(sha3), isNull);

        // Trashed items still count as existing duplicates.
        await repo.setTrashedAt('s1', 999);
        expect((await repo.findItemBySha256(sha1))?.id, 's1');
      },
    );

    test('active / trash / expired listings and setters', () async {
      await repo.insertItem(makeItem('active1', importedAt: 10));
      await repo.insertItem(makeItem('active2', importedAt: 20));
      await repo.insertItem(
        makeItem('trashedOld', importedAt: 30, trashedAt: 100),
      );
      await repo.insertItem(
        makeItem('trashedNew', importedAt: 40, trashedAt: 500),
      );

      final active = await repo.listActiveItems();
      expect(active.map((i) => i.id).toSet(), {'active1', 'active2'});

      final trash = await repo.listTrashItems();
      expect(trash.map((i) => i.id).toSet(), {'trashedOld', 'trashedNew'});
      expect(trash.first.id, 'trashedNew', reason: 'ordered by trashedAt desc');

      final expired = await repo.listExpiredTrash(500);
      expect(
        expired.map((i) => i.id),
        ['trashedOld'],
        reason: 'cutoff is exclusive (strictly older than cutoff)',
      );
      expect((await repo.listExpiredTrash(501)).map((i) => i.id).toSet(), {
        'trashedOld',
        'trashedNew',
      });

      await repo.setTrashedAt('active1', 777);
      expect((await repo.getItem('active1'))!.trashedAtMs, 777);
      await repo.setTrashedAt('active1', null);
      expect((await repo.getItem('active1'))!.trashedAtMs, isNull);

      await repo.setFavorite('active2', true);
      expect((await repo.getItem('active2'))!.isFavorite, isTrue);

      await repo.deleteItemRow('active2');
      expect(await repo.getItem('active2'), isNull);
    });

    test('inserting duplicate id fails', () async {
      await repo.insertItem(makeItem('dup'));
      await expectLater(repo.insertItem(makeItem('dup')), throwsA(anything));
    });
  });

  group('albums', () {
    test('CRUD, ordering, duplicate membership, cover and cascade', () async {
      final a = Album(
        id: 'al1',
        name: 'Trips',
        coverItemId: null,
        createdAtMs: 1,
        updatedAtMs: 10,
      );
      final b = Album(
        id: 'al2',
        name: 'Family',
        coverItemId: null,
        createdAtMs: 2,
        updatedAtMs: 20,
      );
      await repo.upsertAlbum(a);
      await repo.upsertAlbum(b);
      expect((await repo.listAlbums()).map((x) => x.id), ['al2', 'al1']);
      expect((await repo.getAlbum('al1'))!.name, 'Trips');

      await repo.insertItem(makeItem('i1'));
      await repo.insertItem(makeItem('i2'));

      await repo.addToAlbum('al1', 'i2', addedAtMs: 100);
      await repo.addToAlbum('al1', 'i1', addedAtMs: 200);
      // Duplicate add is ignored.
      await repo.addToAlbum('al1', 'i2', addedAtMs: 300);

      final album = (await repo.getAlbum('al1'))!;
      expect(album.coverItemId, 'i2');
      expect(
        album.updatedAtMs,
        200,
        reason: 'duplicate add must not bump updatedAt',
      );

      final items = await repo.listAlbumItems('al1');
      expect(items.map((i) => i.id), [
        'i2',
        'i1',
      ], reason: 'ordered by addedAt asc');
      expect(await repo.albumIdsForItem('i2'), {'al1'});

      await repo.removeFromAlbum('al1', 'i2');
      expect((await repo.listAlbumItems('al1')).map((i) => i.id), ['i1']);

      await repo.upsertAlbum(album.copyWith(name: 'Renamed'));
      expect((await repo.getAlbum('al1'))!.name, 'Renamed');

      // Deleting the album removes memberships but not items.
      await repo.deleteAlbum('al1');
      expect(await repo.getAlbum('al1'), isNull);
      expect(await repo.listAlbumItems('al1'), isEmpty);
      expect(await repo.getItem('i1'), isNotNull);

      // Deleting an item removes its album memberships.
      await repo.insertItem(makeItem('i3'));
      await repo.addToAlbum('al2', 'i3', addedAtMs: 400);
      await repo.deleteItemRow('i3');
      expect(await repo.listAlbumItems('al2'), isEmpty);
    });

    test('upsertAlbum updates an existing row', () async {
      await repo.upsertAlbum(
        Album(
          id: 'x',
          name: 'One',
          coverItemId: null,
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      await repo.upsertAlbum(
        Album(
          id: 'x',
          name: 'Two',
          coverItemId: 'i',
          createdAtMs: 1,
          updatedAtMs: 2,
        ),
      );
      final albums = await repo.listAlbums();
      expect(albums, hasLength(1));
      expect(albums.single.name, 'Two');
      expect(albums.single.coverItemId, 'i');
    });

    test('deleting an item clears it as album cover', () async {
      await repo.insertItem(makeItem('cover-item'));
      await repo.upsertAlbum(
        Album(
          id: 'al',
          name: 'Cover test',
          coverItemId: null,
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      await repo.addToAlbum('al', 'cover-item', addedAtMs: 2);
      expect((await repo.getAlbum('al'))!.coverItemId, 'cover-item');

      await repo.deleteItemRow('cover-item');

      expect((await repo.getAlbum('al'))!.coverItemId, isNull);
      expect(await repo.listAlbumItems('al'), isEmpty);
    });
  });

  group('import jobs', () {
    ImportJob job(
      String id,
      ImportJobState state, {
      int createdAt = 1,
      String? itemId,
    }) {
      return ImportJob(
        id: id,
        sourceMediaId: 'media-$id',
        itemId: itemId,
        state: state,
        attempts: 1,
        sourceSize: 100,
        sourceModifiedAtMs: 200,
        lastError: null,
        createdAtMs: createdAt,
        updatedAtMs: createdAt,
      );
    }

    test('insert, update, get, and open-job listing', () async {
      await repo.insertImportJob(
        job('j1', ImportJobState.pending, createdAt: 2),
      );
      await repo.insertImportJob(job('j2', ImportJobState.done, createdAt: 1));
      await repo.insertImportJob(job('j3', ImportJobState.kept, createdAt: 3));
      await repo.insertImportJob(
        job('j4', ImportJobState.failed, createdAt: 4),
      );
      await repo.insertImportJob(
        job('j5', ImportJobState.deleteRequested, createdAt: 5),
      );
      await repo.insertItem(makeItem('it1'));
      await repo.insertImportJob(
        job('j6', ImportJobState.copied, createdAt: 6, itemId: 'it1'),
      );
      await repo.insertImportJob(
        job('j7', ImportJobState.verified, createdAt: 7, itemId: 'it1'),
      );

      final open = await repo.listOpenImportJobs();
      expect(open.map((j) => j.id).toList(), ['j1', 'j5', 'j6', 'j7']);

      final stored = (await repo.getImportJob('j1'))!;
      expect(stored.sourceMediaId, 'media-j1');
      expect(stored.sourceSize, 100);
      expect(stored.sourceModifiedAtMs, 200);
      expect(stored.state, ImportJobState.pending);
      expect(stored.itemId, isNull);

      final updated = stored.copyWith(
        state: ImportJobState.copied,
        itemId: 'it1',
        attempts: 2,
        lastError: 'note',
        updatedAtMs: 999,
      );
      await repo.updateImportJob(updated);
      final reloaded = (await repo.getImportJob('j1'))!;
      expect(reloaded.state, ImportJobState.copied);
      expect(reloaded.itemId, 'it1');
      expect(reloaded.attempts, 2);
      expect(reloaded.lastError, 'note');
      expect(reloaded.updatedAtMs, 999);
      expect(await repo.getImportJob('missing'), isNull);
    });

    test('open job listing is ordered by createdAt asc', () async {
      await repo.insertImportJob(
        job('late', ImportJobState.pending, createdAt: 30),
      );
      await repo.insertImportJob(
        job('early', ImportJobState.pending, createdAt: 10),
      );
      final open = await repo.listOpenImportJobs();
      expect(open.map((j) => j.id), ['early', 'late']);
    });

    test(
      'deleting an item referenced by an import job clears the reference',
      () async {
        await repo.insertItem(makeItem('it2'));
        await repo.insertImportJob(
          job('j8', ImportJobState.done, itemId: 'it2'),
        );

        await repo.deleteItemRow('it2');

        expect(await repo.getItem('it2'), isNull);
        final remaining = (await repo.getImportJob('j8'))!;
        expect(remaining.itemId, isNull);
        expect(remaining.state, ImportJobState.done);
      },
    );

    test(
      'deleting inside a transaction clears done and skipped job references',
      () async {
        await repo.insertItem(makeItem('it3'));
        await repo.insertImportJob(
          job('j9', ImportJobState.done, itemId: 'it3'),
        );
        await repo.insertImportJob(
          job('j10', ImportJobState.skipped, itemId: 'it3'),
        );

        await repo.transaction(() async {
          await repo.deleteItemRow('it3');
        });

        expect(await repo.getItem('it3'), isNull);
        expect((await repo.getImportJob('j9'))!.itemId, isNull);
        expect((await repo.getImportJob('j10'))!.itemId, isNull);
      },
    );
  });

  group('settings and maintenance', () {
    test('settings set/overwrite/get', () async {
      expect(await repo.getSetting('k'), isNull);
      await repo.setSetting('k', 'v1');
      expect(await repo.getSetting('k'), 'v1');
      await repo.setSetting('k', 'v2');
      expect(await repo.getSetting('k'), 'v2');
    });

    test('transaction commits and rolls back atomically', () async {
      await repo.transaction(() async {
        await repo.insertItem(makeItem('tx1'));
        await repo.setSetting('s', '1');
      });
      expect(await repo.getItem('tx1'), isNotNull);
      expect(await repo.getSetting('s'), '1');

      await expectLater(
        repo.transaction(() async {
          await repo.insertItem(makeItem('tx2'));
          throw StateError('boom');
        }),
        throwsA(isA<StateError>()),
      );
      expect(await repo.getItem('tx2'), isNull);
    });

    test('compactAfterDelete executes without error', () async {
      await repo.insertItem(makeItem('gone'));
      await repo.deleteItemRow('gone');
      await repo.compactAfterDelete();
      expect(await repo.getItem('gone'), isNull);

      final fk = await db.customSelect('PRAGMA foreign_keys').getSingle();
      expect(fk.data.values.first, 1);
    });
  });

  group('notes fields and SQL pagination', () {
    test(
      'pinned and updatedAt round trip and default for legacy rows',
      () async {
        await repo.insertItem(
          makeItem(
            'pin1',
            kind: ItemKind.note,
          ).copyWith(pinned: true, updatedAtMs: 7777),
        );
        final loaded = (await repo.getItem('pin1'))!;
        expect(loaded.pinned, isTrue);
        expect(loaded.updatedAtMs, 7777);
        expect(loaded.updatedAtOrImportedMs, 7777);

        await repo.updateItem(
          loaded.copyWith(pinned: false, updatedAtMs: 8888),
        );
        final again = (await repo.getItem('pin1'))!;
        expect(again.pinned, isFalse);
        expect(again.updatedAtMs, 8888);

        await repo.insertItem(makeItem('plain'));
        final plain = (await repo.getItem('plain'))!;
        expect(plain.pinned, isFalse);
        expect(plain.updatedAtMs, isNull);
        expect(plain.updatedAtOrImportedMs, plain.importedAtMs);
      },
    );

    Future<void> seed() async {
      await repo.insertItem(
        makeItem(
          'p1',
          takenAt: 500,
          importedAt: 900,
          size: 300,
        ).copyWith(title: 'Beach sunset'),
      );
      await repo.insertItem(
        makeItem(
          'p2',
          kind: ItemKind.video,
          takenAt: 1500,
          importedAt: 1600,
          favorite: true,
          size: 100,
        ).copyWith(title: 'Concert clip', durationMs: 5000),
      );
      await repo.insertItem(
        makeItem(
          'p3',
          kind: ItemKind.photo,
          takenAt: null,
          importedAt: 2500,
          size: 200,
        ).copyWith(title: '100% pure'),
      );
      await repo.insertItem(
        makeItem(
          'p4',
          kind: ItemKind.video,
          takenAt: 2000,
          importedAt: 1200,
          favorite: true,
          size: 400,
        ).copyWith(title: 'under_score', durationMs: 9000),
      );
      await repo.insertItem(
        makeItem(
          'n1',
          kind: ItemKind.note,
          takenAt: null,
          importedAt: 2800,
          size: 30,
          thumb: null,
        ).copyWith(title: 'Shopping list'),
      );
      await repo.insertItem(
        makeItem('t1', takenAt: 100, importedAt: 100, trashedAt: 5),
      );
    }

    Future<List<String>> queryIds({
      Set<ItemKind> kinds = const {
        ItemKind.photo,
        ItemKind.video,
        ItemKind.note,
      },
      bool favoritesOnly = false,
      int? startMs,
      int? endMs,
      String queryText = '',
      bool searchNoteBodies = false,
      Set<String> matchedNoteBodyIds = const {},
      GallerySort sort = GallerySort.takenNewest,
      int limit = 50,
      int offset = 0,
    }) async {
      final rows = await repo.queryActiveItems(
        kinds: kinds,
        favoritesOnly: favoritesOnly,
        startMs: startMs,
        endMs: endMs,
        queryText: queryText,
        searchNoteBodies: searchNoteBodies,
        matchedNoteBodyIds: matchedNoteBodyIds,
        sort: sort,
        limit: limit,
        offset: offset,
      );
      return rows.map((r) => r.id).toList();
    }

    test('kinds, favorites, trashed exclusion, and empty kinds', () async {
      await seed();
      expect(await queryIds(), ['n1', 'p3', 'p4', 'p2', 'p1']);
      expect(await queryIds(kinds: {ItemKind.photo}), ['p3', 'p1']);
      expect(await queryIds(favoritesOnly: true), ['p4', 'p2']);
      expect(
        await queryIds(kinds: {ItemKind.photo}, favoritesOnly: true),
        isEmpty,
      );
      expect(await queryIds(kinds: {}), isEmpty);
      final notes = await repo.listActiveNoteItems();
      expect(notes.map((n) => n.id), ['n1']);
    });

    test(
      'date range uses taken date falling back to imported, inclusive',
      () async {
        await seed();
        expect(await queryIds(startMs: 1500, endMs: 2500), ['p3', 'p4', 'p2']);
        expect(await queryIds(startMs: 2600), ['n1']);
        expect(await queryIds(endMs: 500), ['p1']);
      },
    );

    test(
      'title search is case-insensitive and escapes LIKE wildcards',
      () async {
        await seed();
        expect(await queryIds(queryText: 'PURE'), ['p3']);
        // '%' must be matched literally, not as a wildcard matching everything.
        expect(await queryIds(queryText: '%'), ['p3']);
        // '_' must be matched literally, not as a single-character wildcard.
        expect(await queryIds(queryText: '_'), ['p4']);
        expect(await queryIds(queryText: 'zzz'), isEmpty);
      },
    );

    test('title search uses Unicode case folding', () async {
      await repo.insertItem(makeItem('u1').copyWith(title: 'Über Äpfel'));
      await repo.insertItem(makeItem('u2').copyWith(title: 'ÜBER ALLES'));
      await repo.insertItem(makeItem('u3').copyWith(title: 'ЖУРНАЛ'));
      await repo.insertItem(makeItem('u4').copyWith(title: 'журнал дня'));

      expect((await queryIds(queryText: 'über')).toSet(), {'u1', 'u2'});
      expect(await queryIds(queryText: 'ÄPFEL'), ['u1']);
      expect((await queryIds(queryText: 'журнал')).toSet(), {'u3', 'u4'});
    });

    test('note body matches only apply to notes when enabled', () async {
      await seed();
      expect(
        await queryIds(
          queryText: 'milk',
          searchNoteBodies: true,
          matchedNoteBodyIds: {'n1'},
        ),
        ['n1'],
      );
      expect(
        await queryIds(
          queryText: 'milk',
          searchNoteBodies: false,
          matchedNoteBodyIds: {'n1'},
        ),
        isEmpty,
      );
      // Title match for a note still works while body search is enabled.
      expect(
        await queryIds(
          queryText: 'shopping',
          searchNoteBodies: true,
          matchedNoteBodyIds: const {},
        ),
        ['n1'],
      );
    });

    test('all sort orders', () async {
      await seed();
      expect(await queryIds(sort: GallerySort.takenNewest), [
        'n1',
        'p3',
        'p4',
        'p2',
        'p1',
      ]);
      expect(await queryIds(sort: GallerySort.takenOldest), [
        'p1',
        'p2',
        'p4',
        'p3',
        'n1',
      ]);
      expect(await queryIds(sort: GallerySort.importedNewest), [
        'n1',
        'p3',
        'p2',
        'p4',
        'p1',
      ]);
      expect(await queryIds(sort: GallerySort.importedOldest), [
        'p1',
        'p4',
        'p2',
        'p3',
        'n1',
      ]);
      expect(await queryIds(sort: GallerySort.nameAsc), [
        'p3',
        'p1',
        'p2',
        'n1',
        'p4',
      ]);
      expect(await queryIds(sort: GallerySort.nameDesc), [
        'p4',
        'n1',
        'p2',
        'p1',
        'p3',
      ]);
      expect(await queryIds(sort: GallerySort.sizeLargest), [
        'p4',
        'p1',
        'p3',
        'p2',
        'n1',
      ]);
      expect(await queryIds(sort: GallerySort.sizeSmallest), [
        'n1',
        'p2',
        'p3',
        'p1',
        'p4',
      ]);
      expect(await queryIds(sort: GallerySort.durationLongest), [
        'p4',
        'p2',
        'p3',
        'p1',
        'n1',
      ]);
    });

    test('limit and offset paginate deterministically', () async {
      await seed();
      expect(await queryIds(limit: 2), ['n1', 'p3']);
      expect(await queryIds(limit: 2, offset: 2), ['p4', 'p2']);
      expect(await queryIds(limit: 5, offset: 4), ['p1']);
      expect(await queryIds(offset: 10), isEmpty);
      expect(await queryIds(limit: 2, sort: GallerySort.nameAsc, offset: 2), [
        'p2',
        'n1',
      ]);
    });

    test('schema v1 database migrates to v2 keeping old rows', () async {
      final dir = await Directory.systemTemp.createTemp('vg_migration_test_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}${Platform.pathSeparator}legacy.db');
      final raw = sqlite3.sqlite3.open(file.path);
      raw.execute('''
        CREATE TABLE items (
          id TEXT PRIMARY KEY,
          kind TEXT NOT NULL,
          title TEXT NOT NULL,
          mime_type TEXT,
          size_bytes INTEGER NOT NULL,
          sha256 BLOB NOT NULL,
          width INTEGER,
          height INTEGER,
          duration_ms INTEGER,
          taken_at INTEGER,
          imported_at INTEGER NOT NULL,
          is_favorite INTEGER NOT NULL DEFAULT 0,
          trashed_at INTEGER,
          file_key_wrapped BLOB NOT NULL,
          blob_file TEXT NOT NULL,
          thumb_file TEXT
        )
      ''');
      raw.execute(
        "INSERT INTO items (id, kind, title, size_bytes, sha256, imported_at, "
        "file_key_wrapped, blob_file) VALUES ('legacy', 'note', 'Old note', 5, X'00', 1000, X'00', 'old.enc')",
      );
      raw.execute('PRAGMA user_version = 1');
      raw.dispose();

      final migrated = AppDatabase(NativeDatabase(file));
      addTearDown(migrated.close);
      final migratedRepo = DriftVaultRepository(migrated);

      final loaded = await migratedRepo.getItem('legacy');
      expect(loaded, isNotNull);
      expect(loaded!.title, 'Old note');
      expect(loaded.pinned, isFalse);
      expect(loaded.updatedAtMs, isNull);

      await migratedRepo.updateItem(
        loaded.copyWith(pinned: true, updatedAtMs: 5555),
      );
      final again = await migratedRepo.getItem('legacy');
      expect(again!.pinned, isTrue);
      expect(again.updatedAtMs, 5555);

      final version =
          await migrated.customSelect('PRAGMA user_version').getSingle();
      expect(version.data.values.first, 2);
    });
  });
}
