import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/core/crypto/crypto_exceptions.dart';
import 'package:vault_gallery/core/crypto/item_key_codec.dart';
import 'package:vault_gallery/core/crypto/key_hierarchy.dart';
import 'package:vault_gallery/core/crypto/secure_bytes.dart';
import 'package:vault_gallery/data/blob_store.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/models.dart';
import 'package:vault_gallery/domain/note_service.dart';
import 'package:vault_gallery/domain/trash_service.dart';

import 'support/fakes.dart';

class _Env {
  final Directory root;
  final VaultLocation location;
  final Uint8List vaultId;
  final VaultSubkeys subkeys;
  final BlobStore blobStore;
  final FakeVaultRepository repo;
  DateTime now;
  var _id = 0;

  _Env._({
    required this.root,
    required this.location,
    required this.vaultId,
    required this.subkeys,
    required this.blobStore,
    required this.repo,
    required this.now,
  });

  DateTime clock() => now;
  String nextId() => 'id-${++_id}';

  static Future<_Env> create() async {
    final root = await Directory.systemTemp.createTemp('vg_trash_note_test_');
    final location = VaultLocation(
      folderId: 'vault',
      directory: Directory(p.join(root.path, 'vault')),
    );
    await location.blobsDir.create(recursive: true);
    await location.thumbsDir.create(recursive: true);
    final vaultId = randomBytes(16);
    final subkeys = await KeyDerivation.deriveSubkeys(
      masterKey: randomBytes(32),
      vaultId: vaultId,
    );
    final blobStore = BlobStore(
      location: location,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
    );
    return _Env._(
      root: root,
      location: location,
      vaultId: vaultId,
      subkeys: subkeys,
      blobStore: blobStore,
      repo: FakeVaultRepository(),
      now: DateTime.utc(2026, 6, 1, 12),
    );
  }

  Future<VaultItem> putItem({
    ItemKind kind = ItemKind.photo,
    required Uint8List bytes,
    Uint8List? thumbBytes,
    int? trashedAtMs,
  }) async {
    final id = nextId();
    final key = randomBytes(32);
    final wrapped = await ItemKeyCodec.wrap(
      itemKey: key,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
      itemId: id,
    );
    final original = await blobStore.writeEncryptedBytes(
      plaintext: bytes,
      itemKey: key,
      isThumb: false,
    );
    BlobWriteResult? thumb;
    if (thumbBytes != null) {
      thumb = await blobStore.writeEncryptedBytes(
        plaintext: thumbBytes,
        itemKey: key,
        isThumb: true,
      );
    }
    final item = VaultItem(
      id: id,
      kind: kind,
      title: 'item-$id',
      mimeType: 'application/octet-stream',
      sizeBytes: bytes.length,
      sha256: original.sha256,
      width: null,
      height: null,
      durationMs: null,
      takenAtMs: null,
      importedAtMs: 1000,
      isFavorite: false,
      trashedAtMs: trashedAtMs,
      fileKeyWrapped: wrapped,
      blobFile: original.fileName,
      thumbFile: thumb?.fileName,
    );
    await repo.insertItem(item);
    return item;
  }

  Future<void> dispose() async {
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }
}

void main() {
  late _Env env;

  setUp(() async {
    env = await _Env.create();
  });

  tearDown(() async {
    await env.dispose();
  });

  group('TrashService', () {
    TrashService makeTrash() => TrashService(
      repository: env.repo,
      blobStore: env.blobStore,
      clock: env.clock,
    );

    test('moveToTrash and restore update trashedAt', () async {
      final item = await env.putItem(bytes: Uint8List.fromList([1, 2, 3]));
      final trash = makeTrash();
      await trash.moveToTrash(item.id);
      var stored = (await env.repo.getItem(item.id))!;
      expect(stored.trashedAtMs, env.now.millisecondsSinceEpoch);
      await trash.restore(item.id);
      stored = (await env.repo.getItem(item.id))!;
      expect(stored.trashedAtMs, isNull);
    });

    test('purgeExpired only deletes items older than 30 days', () async {
      final nowMs = env.now.millisecondsSinceEpoch;
      const day = Duration.millisecondsPerDay;
      final expired = await env.putItem(
        bytes: Uint8List(500),
        thumbBytes: Uint8List(50),
        trashedAtMs: nowMs - 31 * day,
      );
      final fresh = await env.putItem(
        bytes: Uint8List(500),
        thumbBytes: Uint8List(50),
        trashedAtMs: nowMs - 10 * day,
      );
      final active = await env.putItem(bytes: Uint8List(500));

      final count = await makeTrash().purgeExpired();

      expect(count, 1);
      expect(await env.repo.getItem(expired.id), isNull);
      expect(await env.repo.getItem(fresh.id), isNotNull);
      expect(await env.repo.getItem(active.id), isNotNull);
      // Key row gone and blob/thumbnail unlinked.
      expect(await env.location.blobFile(expired.blobFile).exists(), isFalse);
      expect(
        await env.location.thumbFile(expired.thumbFile!).exists(),
        isFalse,
      );
      // Fresh item files remain.
      expect(await env.location.blobFile(fresh.blobFile).exists(), isTrue);
      expect(env.repo.compactCalls, greaterThanOrEqualTo(1));
    });

    test('30 day boundary: exactly 30 days is not expired yet', () async {
      final nowMs = env.now.millisecondsSinceEpoch;
      const day = Duration.millisecondsPerDay;
      final boundary = await env.putItem(
        bytes: Uint8List(10),
        trashedAtMs: nowMs - 30 * day,
      );
      final justOver = await env.putItem(
        bytes: Uint8List(10),
        trashedAtMs: nowMs - 30 * day - 1,
      );

      final count = await makeTrash().purgeExpired();

      expect(count, 1);
      expect(await env.repo.getItem(boundary.id), isNotNull);
      expect(await env.repo.getItem(justOver.id), isNull);
    });

    test('bulk move to trash, restore, and purgeMany', () async {
      final a = await env.putItem(bytes: Uint8List(10));
      final b = await env.putItem(bytes: Uint8List(20));
      final c = await env.putItem(bytes: Uint8List(30));
      final trash = makeTrash();

      expect(await trash.moveManyToTrash([a.id, b.id]), 2);
      final nowMs = env.now.millisecondsSinceEpoch;
      expect((await env.repo.getItem(a.id))!.trashedAtMs, nowMs);
      expect((await env.repo.getItem(b.id))!.trashedAtMs, nowMs);
      expect((await env.repo.getItem(c.id))!.trashedAtMs, isNull);

      expect(await trash.restoreMany([a.id]), 1);
      expect((await env.repo.getItem(a.id))!.trashedAtMs, isNull);
      expect((await env.repo.getItem(b.id))!.trashedAtMs, isNotNull);

      // purgeMany only permanently deletes trashed items; active c is ignored.
      expect(await trash.purgeMany([b.id, c.id]), 1);
      expect(await env.repo.getItem(b.id), isNull);
      expect(await env.repo.getItem(c.id), isNotNull);
      expect(await env.location.blobFile(b.blobFile).exists(), isFalse);
      expect(await env.location.blobFile(c.blobFile).exists(), isTrue);
      expect(await trash.moveManyToTrash(const []), 0);
      expect(await trash.restoreMany(const []), 0);
      expect(await trash.purgeMany(const []), 0);
    });

    test('purgeNow deletes immediately', () async {
      final item = await env.putItem(
        bytes: Uint8List(200),
        thumbBytes: Uint8List(20),
        trashedAtMs: env.now.millisecondsSinceEpoch,
      );
      await makeTrash().purgeNow(item.id);
      expect(await env.repo.getItem(item.id), isNull);
      expect(await env.location.blobFile(item.blobFile).exists(), isFalse);
      expect(await env.location.thumbFile(item.thumbFile!).exists(), isFalse);
    });

    test('purgeNow is a no-op for missing items', () async {
      await makeTrash().purgeNow('does-not-exist');
      expect(env.repo.compactCalls, 0);
    });

    test(
      'sweepOrphans removes unreferenced blobs, thumbs, and .part files',
      () async {
        final kept = await env.putItem(
          bytes: Uint8List(100),
          thumbBytes: Uint8List(10),
        );
        final trashed = await env.putItem(
          bytes: Uint8List(100),
          thumbBytes: Uint8List(10),
          trashedAtMs: env.now.millisecondsSinceEpoch,
        );
        final strayBlob = File(
          p.join(env.location.blobsDir.path, 'deadbeef.enc'),
        );
        await strayBlob.writeAsBytes([1, 2, 3], flush: true);
        final partBlob = File(
          p.join(env.location.blobsDir.path, 'partial.enc.part'),
        );
        await partBlob.writeAsBytes([1, 2, 3], flush: true);
        final strayThumb = File(
          p.join(env.location.thumbsDir.path, 'cafebabe.enc'),
        );
        await strayThumb.writeAsBytes([1, 2, 3], flush: true);

        final removed = await makeTrash().sweepOrphans();

        expect(removed, 3);
        expect(await strayBlob.exists(), isFalse);
        expect(await partBlob.exists(), isFalse);
        expect(await strayThumb.exists(), isFalse);
        expect(await env.location.blobFile(kept.blobFile).exists(), isTrue);
        expect(await env.location.thumbFile(kept.thumbFile!).exists(), isTrue);
        expect(
          await env.location.blobFile(trashed.blobFile).exists(),
          isTrue,
          reason: 'trashed items are restorable until purged',
        );
        expect(
          await env.location.thumbFile(trashed.thumbFile!).exists(),
          isTrue,
        );
      },
    );
  });

  group('NoteService', () {
    NoteService makeNotes() => NoteService(
      repository: env.repo,
      blobStore: env.blobStore,
      newId: env.nextId,
      clock: env.clock,
    );

    test('create + read round trip with unicode body', () async {
      final notes = makeNotes();
      final item = await notes.createNote(
        title: '  Trip ideas  ',
        body: 'Zürich → Kyoto\nline two ✓',
      );
      expect(item.kind, ItemKind.note);
      expect(item.title, 'Trip ideas');
      expect(item.thumbFile, isNull);
      expect(item.blobFile, endsWith('.enc'));
      final body = 'Zürich → Kyoto\nline two ✓';
      expect(item.sizeBytes, utf8.encode(body).length);
      expect(
        item.sha256,
        Uint8List.fromList(crypto.sha256.convert(utf8.encode(body)).bytes),
      );
      expect(await notes.readNoteBody(item), body);
      // Stored plaintext is actually encrypted.
      final raw = await env.location.blobFile(item.blobFile).readAsBytes();
      expect(String.fromCharCodes(raw).contains('Kyoto'), isFalse);
      expect((await env.repo.getItem(item.id))!.title, 'Trip ideas');
    });

    test('defaults empty title and supports empty body', () async {
      final notes = makeNotes();
      final item = await notes.createNote(title: '   ', body: '');
      expect(item.title, 'Untitled note');
      expect(item.sizeBytes, 0);
      expect(await notes.readNoteBody(item), '');
    });

    test(
      'updateNote writes a new blob, updates row, removes old blob',
      () async {
        final notes = makeNotes();
        final item = await notes.createNote(title: 'First', body: 'old body');
        final updated = await notes.updateNote(
          item,
          title: 'Second',
          body: 'new body with more text',
        );
        expect(updated.id, item.id);
        expect(updated.title, 'Second');
        expect(updated.blobFile, isNot(item.blobFile));
        expect(await env.location.blobFile(item.blobFile).exists(), isFalse);
        expect(await env.location.blobFile(updated.blobFile).exists(), isTrue);
        expect(await notes.readNoteBody(updated), 'new body with more text');
        expect((await env.repo.getItem(item.id))!.title, 'Second');
        expect(env.repo.items, hasLength(1));
      },
    );

    test('wrapped note key is bound to its item id', () async {
      final notes = makeNotes();
      final a = await notes.createNote(title: 'A', body: 'secret A');
      final b = await notes.createNote(title: 'B', body: 'secret B');
      final tampered = a.copyWith(fileKeyWrapped: b.fileKeyWrapped);
      await expectLater(
        env.blobStore.readBlobBytes(item: tampered, isThumb: false),
        throwsA(isA<AuthenticationException>()),
      );
    });
  });
}
