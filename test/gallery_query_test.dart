import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault_gallery/domain/gallery_query.dart';
import 'package:vault_gallery/domain/models.dart';

VaultItem _item(
  String id, {
  ItemKind kind = ItemKind.photo,
  String? title,
  int? takenAtMs = 1000,
  int importedAtMs = 2000,
  int sizeBytes = 100,
  int? durationMs,
  bool isFavorite = false,
}) {
  return VaultItem(
    id: id,
    kind: kind,
    title: title ?? 'Item $id',
    mimeType: 'image/jpeg',
    sizeBytes: sizeBytes,
    sha256: Uint8List(32),
    width: 10,
    height: 10,
    durationMs: durationMs,
    takenAtMs: takenAtMs,
    importedAtMs: importedAtMs,
    isFavorite: isFavorite,
    trashedAtMs: null,
    fileKeyWrapped: Uint8List(60),
    blobFile: '$id.enc',
    thumbFile: null,
  );
}

void main() {
  group('GalleryQuery', () {
    final photo = _item(
      'photo',
      title: 'Beach sunset',
      takenAtMs: 500,
      importedAtMs: 900,
    );
    final video = _item(
      'video',
      kind: ItemKind.video,
      title: 'Concert clip',
      takenAtMs: 1500,
      importedAtMs: 1600,
      isFavorite: true,
    );
    final note = _item(
      'note',
      kind: ItemKind.note,
      title: 'Shopping list',
      takenAtMs: null,
      importedAtMs: 2500,
    );
    final favNote = _item(
      'favnote',
      kind: ItemKind.note,
      title: 'Recipe',
      takenAtMs: null,
      importedAtMs: 3000,
      isFavorite: true,
    );
    final all = [photo, video, note, favNote];

    test('kind filter and default media kinds', () {
      const media = GalleryQuery(kinds: {ItemKind.photo, ItemKind.video});
      expect(media.apply(all).map((e) => e.id), ['photo', 'video']);
      expect(media.isActive, isFalse);

      const withNotes = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
      );
      expect(withNotes.apply(all).map((e) => e.id), [
        'photo',
        'video',
        'note',
        'favnote',
      ]);
      expect(withNotes.isActive, isTrue);

      const onlyNotes = GalleryQuery(kinds: {ItemKind.note});
      expect(onlyNotes.apply(all).map((e) => e.id), ['note', 'favnote']);
    });

    test('favorites only combines with kinds', () {
      const favs = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
        favoritesOnly: true,
      );
      expect(favs.apply(all).map((e) => e.id), ['video', 'favnote']);
      expect(favs.isActive, isTrue);

      const favMedia = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video},
        favoritesOnly: true,
      );
      expect(favMedia.apply(all).map((e) => e.id), ['video']);
    });

    test('empty kinds matches nothing', () {
      const none = GalleryQuery(kinds: {});
      expect(none.apply(all), isEmpty);
      expect(none.isActive, isTrue);
    });

    test(
      'date range is inclusive and uses taken date falling back to imported',
      () {
        // photo.sortTimeMs = 500, video = 1500, note/favnote = imported (2500, 3000)
        const range = GalleryQuery(
          kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
          startMs: 500,
          endMs: 2500,
        );
        expect(range.apply(all).map((e) => e.id), ['photo', 'video', 'note']);
        expect(range.isActive, isTrue);

        const onlyStart = GalleryQuery(
          kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
          startMs: 1600,
        );
        expect(onlyStart.apply(all).map((e) => e.id), ['note', 'favnote']);

        const onlyEnd = GalleryQuery(
          kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
          endMs: 600,
        );
        expect(onlyEnd.apply(all).map((e) => e.id), ['photo']);
      },
    );

    test('title search is case-insensitive and trims whitespace', () {
      const q = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
        query: '  CONCERT  ',
      );
      expect(q.apply(all).map((e) => e.id), ['video']);
      expect(q.isActive, isTrue);

      const none = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
        query: 'zzz',
      );
      expect(none.apply(all), isEmpty);
    });

    test('note body search only matches note ids when enabled', () {
      const query = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
        query: 'milk',
        searchNoteBodies: true,
        matchedNoteBodyIds: {'note', 'photo'},
      );
      expect(query.apply(all).map((e) => e.id), ['note']);

      const disabled = GalleryQuery(
        kinds: {ItemKind.photo, ItemKind.video, ItemKind.note},
        query: 'milk',
        searchNoteBodies: false,
        matchedNoteBodyIds: {'note'},
      );
      expect(disabled.apply(all), isEmpty);

      // A title match still matches even if body search is off/empty.
      const titleMatch = GalleryQuery(
        kinds: {ItemKind.note},
        query: 'recipe',
        searchNoteBodies: true,
        matchedNoteBodyIds: {},
      );
      expect(titleMatch.apply(all).map((e) => e.id), ['favnote']);
    });
  });

  group('notes sort', () {
    VaultItem note(
      String id, {
      required int created,
      int? updated,
      bool pinned = false,
      required String title,
    }) {
      return _item(
        id,
        kind: ItemKind.note,
        title: title,
        takenAtMs: null,
        importedAtMs: created,
      ).copyWith(pinned: pinned, updatedAtMs: updated);
    }

    final a = note('a', created: 100, updated: 300, title: 'Alpha');
    final b = note('b', created: 200, updated: 200, title: 'beta');
    final c = note(
      'c',
      created: 300,
      updated: null,
      pinned: true,
      title: 'Gamma',
    );
    final d = note('d', created: 400, updated: 500, title: 'delta');
    final notes = [a, b, c, d];

    List<String> ids(NotesSort sort) =>
        sortNotes(notes, sort).map((n) => n.id).toList();

    test('pinned notes always come first', () {
      for (final sort in NotesSort.values) {
        expect(ids(sort).first, 'c', reason: 'pinned note first for $sort');
      }
    });

    test('updated sort uses updatedAt falling back to importedAt', () {
      expect(ids(NotesSort.updatedDesc), ['c', 'd', 'a', 'b']);
    });

    test('created sort and title sort', () {
      expect(ids(NotesSort.createdDesc), ['c', 'd', 'b', 'a']);
      expect(ids(NotesSort.titleAsc), ['c', 'a', 'b', 'd']);
    });

    test('setting value round trip', () {
      for (final sort in NotesSort.values) {
        expect(NotesSort.fromSetting(sort.settingValue), sort);
      }
      expect(NotesSort.fromSetting(null), NotesSort.updatedDesc);
      expect(NotesSort.fromSetting('bogus'), NotesSort.updatedDesc);
    });
  });

  group('sortGalleryItems', () {
    // sortTimeMs: a=100 (taken), b=300 (taken), c=400 (imported fallback).
    final a = _item(
      'a',
      kind: ItemKind.video,
      title: 'banana',
      takenAtMs: 100,
      importedAtMs: 500,
      sizeBytes: 300,
      durationMs: 5000,
    );
    final b = _item(
      'b',
      kind: ItemKind.video,
      title: 'Apple',
      takenAtMs: 300,
      importedAtMs: 100,
      sizeBytes: 100,
      durationMs: null,
    );
    final c = _item(
      'c',
      kind: ItemKind.video,
      title: 'cherry',
      takenAtMs: null,
      importedAtMs: 400,
      sizeBytes: 200,
      durationMs: 9000,
    );
    final items = [a, b, c];

    List<String> ids(GallerySort sort) =>
        sortGalleryItems(items, sort).map((e) => e.id).toList();

    test('date taken sorts use taken date falling back to imported', () {
      expect(ids(GallerySort.takenNewest), ['c', 'b', 'a']);
      expect(ids(GallerySort.takenOldest), ['a', 'b', 'c']);
    });

    test('date imported sorts', () {
      expect(ids(GallerySort.importedNewest), ['a', 'c', 'b']);
      expect(ids(GallerySort.importedOldest), ['b', 'c', 'a']);
    });

    test('name and size sorts', () {
      expect(ids(GallerySort.nameAsc), ['b', 'a', 'c']);
      expect(ids(GallerySort.nameDesc), ['c', 'a', 'b']);
      expect(ids(GallerySort.sizeLargest), ['a', 'c', 'b']);
      expect(ids(GallerySort.sizeSmallest), ['b', 'c', 'a']);
    });

    test('duration sort puts items without duration last', () {
      expect(ids(GallerySort.durationLongest), ['c', 'a', 'b']);
      final sorted = sortGalleryItems(items, GallerySort.durationLongest);
      expect(sorted.last.durationMs, isNull);
    });

    test('sort does not mutate the input list', () {
      final input = [a, b, c];
      sortGalleryItems(input, GallerySort.nameAsc);
      expect(input.map((e) => e.id), ['a', 'b', 'c']);
    });

    test('ties are broken deterministically by name then id', () {
      final x = _item('x', title: 'Same', takenAtMs: 50);
      final y = _item('y', title: 'Same', takenAtMs: 50);
      final z = _item('z', title: 'Alpha', takenAtMs: 50);
      expect(
        sortGalleryItems([y, x, z], GallerySort.takenNewest).map((e) => e.id),
        ['z', 'x', 'y'],
      );
    });

    test('setting value round trip and grouping metadata', () {
      for (final sort in GallerySort.values) {
        expect(GallerySort.fromSetting(sort.settingValue), sort);
      }
      expect(GallerySort.fromSetting(null), GallerySort.takenNewest);
      expect(GallerySort.fromSetting('bogus'), GallerySort.takenNewest);

      expect(GallerySort.takenNewest.groupedByDay, isTrue);
      expect(GallerySort.importedNewest.groupedByDay, isTrue);
      expect(GallerySort.nameAsc.groupedByDay, isFalse);
      expect(GallerySort.durationLongest.groupedByDay, isFalse);

      expect(GallerySort.takenNewest.groupTimeMs(c), c.sortTimeMs);
      expect(GallerySort.importedNewest.groupTimeMs(c), c.importedAtMs);
      expect(GallerySort.importedOldest.groupTimeMs(a), a.importedAtMs);
    });
  });
}
