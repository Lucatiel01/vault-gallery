import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/core/crypto/blob_cipher.dart';
import 'package:vault_gallery/core/crypto/item_key_codec.dart';
import 'package:vault_gallery/core/crypto/key_hierarchy.dart';
import 'package:vault_gallery/core/crypto/secure_bytes.dart';
import 'package:vault_gallery/data/blob_store.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/import_service.dart';
import 'package:vault_gallery/domain/models.dart';

import 'support/fakes.dart';

class _TestEnv {
  final Directory root;
  final VaultLocation location;
  final Uint8List vaultId;
  final Uint8List masterKey;
  final VaultSubkeys subkeys;
  final BlobStore blobStore;
  final FakeVaultRepository repo;
  final FakeMediaSource media;
  late final DateTime Function() clock;
  var _now = DateTime.utc(2026, 6, 1, 12);
  var _idCounter = 0;

  _TestEnv._({
    required this.root,
    required this.location,
    required this.vaultId,
    required this.masterKey,
    required this.subkeys,
    required this.blobStore,
    required this.repo,
    required this.media,
  }) {
    clock = _tick;
  }

  DateTime _tick() {
    _now = _now.add(const Duration(seconds: 1));
    return _now;
  }

  String nextId() => 'test-id-${++_idCounter}';

  static Future<_TestEnv> create() async {
    final root = await Directory.systemTemp.createTemp('vg_import_test_');
    final location = VaultLocation(
      folderId: 'vault',
      directory: Directory(p.join(root.path, 'vault')),
    );
    await location.directory.create(recursive: true);
    await location.blobsDir.create(recursive: true);
    await location.thumbsDir.create(recursive: true);
    final vaultId = randomBytes(16);
    final masterKey = randomBytes(32);
    final subkeys = await KeyDerivation.deriveSubkeys(
      masterKey: masterKey,
      vaultId: vaultId,
    );
    final blobStore = BlobStore(
      location: location,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
    );
    return _TestEnv._(
      root: root,
      location: location,
      vaultId: vaultId,
      masterKey: masterKey,
      subkeys: subkeys,
      blobStore: blobStore,
      repo: FakeVaultRepository(),
      media: FakeMediaSource(),
    );
  }

  ImportService makeService({BlobStore? store}) {
    return ImportService(
      repository: repo,
      blobStore: store ?? blobStore,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
      mediaSource: media,
      newId: nextId,
      clock: clock,
    );
  }

  Future<FakeAsset> addAsset(
    String id, {
    ItemKind kind = ItemKind.photo,
    Uint8List? bytes,
    Uint8List? thumbnail,
    int? modifiedAtMs,
  }) async {
    final content =
        bytes ??
        Uint8List.fromList(List.generate(120000, (i) => (i * 7 + 3) % 256));
    final file = File(p.join(root.path, 'source_$id.bin'));
    await file.writeAsBytes(content, flush: true);
    final asset = SourceAsset(
      id: id,
      kind: kind,
      title: 'IMG_$id.jpg',
      mimeType: kind == ItemKind.video ? 'video/mp4' : 'image/jpeg',
      width: 4000,
      height: 3000,
      durationMs: kind == ItemKind.video ? 12000 : null,
      sizeBytes: content.length,
      takenAtMs: DateTime.utc(2026, 5, 20).millisecondsSinceEpoch,
      modifiedAtMs:
          modifiedAtMs ?? DateTime.utc(2026, 5, 21).millisecondsSinceEpoch,
    );
    final fake = FakeAsset(
      asset: asset,
      file: file,
      thumbnail:
          thumbnail ??
          Uint8List.fromList(List.generate(2048, (i) => (i * 13) % 256)),
    );
    media.assets[id] = fake;
    return fake;
  }

  /// Inserts an item with a real encrypted blob, bypassing ImportService.
  Future<VaultItem> putItem({
    required ItemKind kind,
    required Uint8List bytes,
    Uint8List? thumbBytes,
    int? trashedAtMs,
  }) async {
    final itemId = nextId();
    final itemKey = randomBytes(32);
    final wrapped = await ItemKeyCodec.wrap(
      itemKey: itemKey,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
      itemId: itemId,
    );
    final original = await blobStore.writeEncryptedBytes(
      plaintext: bytes,
      itemKey: itemKey,
      isThumb: false,
    );
    BlobWriteResult? thumb;
    if (thumbBytes != null) {
      thumb = await blobStore.writeEncryptedBytes(
        plaintext: thumbBytes,
        itemKey: itemKey,
        isThumb: true,
      );
    }
    final item = VaultItem(
      id: itemId,
      kind: kind,
      title: 'item-$itemId',
      mimeType: 'image/jpeg',
      sizeBytes: bytes.length,
      sha256: original.sha256,
      width: 100,
      height: 100,
      durationMs: null,
      takenAtMs: 1000,
      importedAtMs: 2000,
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

class _ThrowingVerifyBlobStore extends BlobStore {
  _ThrowingVerifyBlobStore({
    required super.location,
    required super.wrapKey,
    required super.vaultId,
  });

  @override
  Future<BlobFileResult> verifyOriginal(VaultItem item) {
    throw Exception('simulated corrupt copy');
  }
}

void main() {
  late _TestEnv env;

  setUp(() async {
    env = await _TestEnv.create();
  });

  tearDown(() async {
    await env.dispose();
  });

  group('ImportService', () {
    test(
      'happy path: encrypts, verifies, deletes original, stores thumbnail',
      () async {
        final fake = await env.addAsset('a1');
        final originalBytes = await fake.file!.readAsBytes();

        final outcome = await env.makeService().importAsset(fake.asset);

        expect(outcome.state, ImportJobState.done);
        expect(outcome.itemId, isNotNull);
        final item = await env.repo.getItem(outcome.itemId!);
        expect(item, isNotNull);
        expect(item!.kind, ItemKind.photo);
        expect(item.title, 'IMG_a1.jpg');
        expect(item.sizeBytes, originalBytes.length);
        expect(
          item.sha256,
          Uint8List.fromList((await env.blobStore.verifyOriginal(item)).sha256),
        );
        expect(item.thumbFile, isNotNull);
        expect(item.trashedAtMs, isNull);

        final decrypted = await env.blobStore.readBlobBytes(
          item: item,
          isThumb: false,
        );
        expect(decrypted, originalBytes);
        final thumb = await env.blobStore.readBlobBytes(
          item: item,
          isThumb: true,
        );
        expect(thumb, fake.thumbnail);

        // Original gone from the gallery, job journal updated.
        expect(env.media.assets.containsKey('a1'), isFalse);
        final job = await env.repo.getImportJob(outcome.jobId);
        expect(job!.state, ImportJobState.done);
        expect(job.itemId, item.id);
        expect(job.attempts, 1);
      },
    );

    test('video metadata and source fields are carried through', () async {
      final fake = await env.addAsset(
        'v1',
        kind: ItemKind.video,
        bytes: Uint8List(70000),
      );
      final outcome = await env.makeService().importAsset(fake.asset);
      expect(outcome.state, ImportJobState.done);
      final item = (await env.repo.getItem(outcome.itemId!))!;
      expect(item.kind, ItemKind.video);
      expect(item.durationMs, 12000);
      expect(item.mimeType, 'video/mp4');
      expect(item.width, 4000);
      expect(item.takenAtMs, DateTime.utc(2026, 5, 20).millisecondsSinceEpoch);
    });

    test('missing thumbnail does not fail import', () async {
      final fake = await env.addAsset('nothumb');
      fake.thumbnail = null;
      final outcome = await env.makeService().importAsset(fake.asset);
      expect(outcome.state, ImportJobState.done);
      final item = (await env.repo.getItem(outcome.itemId!))!;
      expect(item.thumbFile, isNull);
    });

    test('declined deletion keeps original and reports KEPT', () async {
      final fake = await env.addAsset('deny');
      env.media.deletionOutcome = DeleteOutcome.denied;

      final outcome = await env.makeService().importAsset(fake.asset);

      expect(outcome.state, ImportJobState.kept);
      expect(outcome.error, contains('declined'));
      expect(env.media.assets.containsKey('deny'), isTrue);
      expect(await fake.file!.exists(), isTrue);
      final item = await env.repo.getItem(outcome.itemId!);
      expect(item, isNotNull, reason: 'verified copy must remain available');
      final job = (await env.repo.getImportJob(outcome.jobId))!;
      expect(job.state, ImportJobState.kept);
    });

    test('deletion error keeps original and reports KEPT', () async {
      final fake = await env.addAsset('err');
      env.media.deletionOutcome = DeleteOutcome.error;
      final outcome = await env.makeService().importAsset(fake.asset);
      expect(outcome.state, ImportJobState.kept);
      expect(env.media.assets.containsKey('err'), isTrue);
    });

    test(
      'original that vanished before delete request is marked DONE',
      () async {
        final fake = await env.addAsset('gone');
        env.media.vanishOnDeleteCheck = true;
        final outcome = await env.makeService().importAsset(fake.asset);
        expect(outcome.state, ImportJobState.done);
        expect(env.media.requestDeletionCalls, 0);
        expect(await env.repo.getItem(outcome.itemId!), isNotNull);
      },
    );

    test('changed original is not deleted and job ends KEPT', () async {
      final fake = await env.addAsset('changed');
      // Simulate the MediaStore entry changing after import.
      final original = fake.asset;
      env.media.getAssetOverride = SourceAsset(
        id: original.id,
        kind: original.kind,
        title: original.title,
        mimeType: original.mimeType,
        width: original.width,
        height: original.height,
        durationMs: original.durationMs,
        sizeBytes: original.sizeBytes + 1,
        takenAtMs: original.takenAtMs,
        modifiedAtMs: original.modifiedAtMs,
      );

      final outcome = await env.makeService().importAsset(original);

      expect(outcome.state, ImportJobState.kept);
      expect(outcome.error, contains('changed'));
      expect(env.media.requestDeletionCalls, 0);
      expect(env.media.assets.containsKey('changed'), isTrue);
    });

    test('missing original fails without creating an item', () async {
      final fake = await env.addAsset('fail');
      env.media.failGetOriginal = true;
      final outcome = await env.makeService().importAsset(fake.asset);
      expect(outcome.state, ImportJobState.failed);
      expect(outcome.itemId, isNull);
      expect(env.repo.items, isEmpty);
      expect(env.media.assets.containsKey('fail'), isTrue);
      final job = (await env.repo.getImportJob(outcome.jobId))!;
      expect(job.state, ImportJobState.failed);
    });

    test(
      'verification failure shreds the copy and leaves original intact',
      () async {
        final fake = await env.addAsset('corrupt');
        final store = _ThrowingVerifyBlobStore(
          location: env.location,
          wrapKey: env.subkeys.wrapKey,
          vaultId: env.vaultId,
        );

        final outcome = await env
            .makeService(store: store)
            .importAsset(fake.asset);

        expect(outcome.state, ImportJobState.failed);
        expect(outcome.error, contains('Verification failed'));
        expect(env.repo.items, isEmpty);
        expect(env.media.assets.containsKey('corrupt'), isTrue);
        expect(env.media.requestDeletionCalls, 0);
        final job = (await env.repo.getImportJob(outcome.jobId))!;
        expect(job.state, ImportJobState.failed);
        expect(job.itemId, isNull);
        // All written blobs/thumbs removed.
        expect(await env.location.blobsDir.list().toList(), isEmpty);
        expect(await env.location.thumbsDir.list().toList(), isEmpty);
      },
    );

    test(
      'duplicate content is skipped, not stored twice, and original kept',
      () async {
        final bytes = Uint8List.fromList(List.generate(5000, (i) => i % 251));
        final first = await env.addAsset('dup1', bytes: bytes);
        final second = await env.addAsset('dup2', bytes: bytes);
        first.thumbnail = null;
        second.thumbnail = null;
        final service = env.makeService();

        final o1 = await service.importAsset(first.asset);
        expect(o1.state, ImportJobState.done);
        expect(env.media.requestDeletionCalls, 1);

        final o2 = await service.importAsset(second.asset);

        expect(o2.state, ImportJobState.skipped);
        expect(o2.itemId, o1.itemId, reason: 'points at the existing copy');
        expect(o2.error, contains('Already in vault'));
        expect(env.repo.items, hasLength(1));
        // The freshly encrypted duplicate blob was removed again.
        expect(
          env.location.blobsDir.listSync().whereType<File>(),
          hasLength(1),
        );
        final stored = (await env.repo.getItem(o1.itemId!))!;
        expect(
          await env.blobStore.readBlobBytes(item: stored, isThumb: false),
          bytes,
        );
        // Second original is untouched and no deletion was requested for it.
        expect(env.media.assets.containsKey('dup2'), isTrue);
        expect(await second.file!.exists(), isTrue);
        expect(env.media.requestDeletionCalls, 1);
        final job = (await env.repo.getImportJob(o2.jobId))!;
        expect(job.state, ImportJobState.skipped);
        expect(job.itemId, o1.itemId);
      },
    );

    test('duplicate of a trashed item is still skipped', () async {
      final bytes = Uint8List.fromList(
        List.generate(2048, (i) => (i * 3) % 255),
      );
      final first = await env.addAsset('dup-trash-1', bytes: bytes);
      final second = await env.addAsset('dup-trash-2', bytes: bytes);
      first.thumbnail = null;
      second.thumbnail = null;
      final service = env.makeService();

      final o1 = await service.importAsset(first.asset);
      expect(o1.state, ImportJobState.done);
      await env.repo.setTrashedAt(o1.itemId!, 12345);

      final o2 = await service.importAsset(second.asset);

      expect(o2.state, ImportJobState.skipped);
      expect(env.repo.items, hasLength(1));
      expect((await env.repo.getItem(o1.itemId!))!.trashedAtMs, 12345);
      expect(env.media.assets.containsKey('dup-trash-2'), isTrue);
    });

    test('reports progress stages in order', () async {
      final fake = await env.addAsset('stages');
      final stages = <ImportStage>[];
      final outcome = await env.makeService().importAsset(
        fake.asset,
        onStage: stages.add,
      );

      expect(outcome.state, ImportJobState.done);
      expect(stages, [
        ImportStage.copying,
        ImportStage.verifying,
        ImportStage.deletingOriginal,
      ]);

      // Kept (declined deletion) still reaches the deletion stage.
      final denied = await env.addAsset(
        'stages-deny',
        bytes: Uint8List.fromList(
          List.generate(4000, (i) => (i * 11 + 3) % 255),
        ),
      );
      env.media.deletionOutcome = DeleteOutcome.denied;
      final deniedStages = <ImportStage>[];
      final deniedOutcome = await env.makeService().importAsset(
        denied.asset,
        onStage: deniedStages.add,
      );
      expect(deniedOutcome.state, ImportJobState.kept);
      expect(deniedStages, [
        ImportStage.copying,
        ImportStage.verifying,
        ImportStage.deletingOriginal,
      ]);
    });

    test(
      'batch: prepares all copies then deletes originals with one prompt',
      () async {
        final first = await env.addAsset(
          'batch1',
          bytes: Uint8List.fromList(List.generate(4000, (i) => (i + 1) % 251)),
        );
        final second = await env.addAsset(
          'batch2',
          bytes: Uint8List.fromList(List.generate(4000, (i) => (i + 2) % 251)),
        );
        final third = await env.addAsset(
          'batch3',
          bytes: Uint8List.fromList(List.generate(4000, (i) => (i + 3) % 251)),
        );
        final service = env.makeService();

        final prepared = <ImportOutcome>[];
        for (final fake in [first, second, third]) {
          final outcome = await service.importAssetPrepared(
            fake.asset,
            keepOriginal: false,
          );
          expect(outcome.state, ImportJobState.verified);
          prepared.add(outcome);
        }
        // Nothing deleted yet; all three verified copies exist.
        expect(env.media.requestDeletionCalls, 0);
        expect(
          env.media.assets.keys,
          containsAll(['batch1', 'batch2', 'batch3']),
        );
        expect(env.repo.items, hasLength(3));

        final outcomes = await service.deleteOriginalsBatch(prepared);

        expect(outcomes.map((o) => o.state), everyElement(ImportJobState.done));
        expect(env.media.requestDeletionCalls, 1);
        expect(env.media.deletionBatches, [
          ['batch1', 'batch2', 'batch3'],
        ]);
        expect(env.media.assets, isEmpty);
        for (final outcome in outcomes) {
          final job = (await env.repo.getImportJob(outcome.jobId))!;
          expect(job.state, ImportJobState.done);
        }
      },
    );

    test(
      'batch: declining the single confirmation keeps every original',
      () async {
        final first = await env.addAsset(
          'keep-a',
          bytes: Uint8List.fromList(List.generate(4000, (i) => (i + 11) % 251)),
        );
        final second = await env.addAsset(
          'keep-b',
          bytes: Uint8List.fromList(List.generate(4000, (i) => (i + 12) % 251)),
        );
        final service = env.makeService();
        final prepared = [
          await service.importAssetPrepared(first.asset, keepOriginal: false),
          await service.importAssetPrepared(second.asset, keepOriginal: false),
        ];
        env.media.deletionOutcome = DeleteOutcome.denied;

        final outcomes = await service.deleteOriginalsBatch(prepared);

        expect(outcomes.map((o) => o.state), everyElement(ImportJobState.kept));
        expect(
          outcomes.map((o) => o.error),
          everyElement(contains('declined')),
        );
        expect(env.media.requestDeletionCalls, 1);
        expect(env.media.deletionBatches, [
          ['keep-a', 'keep-b'],
        ]);
        expect(env.media.assets.keys, containsAll(['keep-a', 'keep-b']));
        for (final outcome in outcomes) {
          expect(await env.repo.getItem(outcome.itemId!), isNotNull);
        }
      },
    );

    test('keepOriginal finishes KEPT without any delete request', () async {
      final fake = await env.addAsset('keep1');
      final outcome = await env.makeService().importAssetPrepared(
        fake.asset,
        keepOriginal: true,
      );

      expect(outcome.state, ImportJobState.kept);
      expect(outcome.itemId, isNotNull);
      expect(env.media.requestDeletionCalls, 0);
      expect(env.media.assets.containsKey('keep1'), isTrue);
      final job = (await env.repo.getImportJob(outcome.jobId))!;
      expect(job.state, ImportJobState.kept);
      expect(await env.repo.getItem(outcome.itemId!), isNotNull);
      expect(await env.makeService().resumeOpenJobs(), isEmpty);
    });
  });

  group('ImportService resume', () {
    Future<ImportJob> insertJob(
      String sourceId,
      ImportJobState state, {
      String? itemId,
      int? sourceSize,
      int? sourceModifiedAtMs,
    }) async {
      final job = ImportJob(
        id: env.nextId(),
        sourceMediaId: sourceId,
        itemId: itemId,
        state: state,
        attempts: 1,
        sourceSize: sourceSize,
        sourceModifiedAtMs: sourceModifiedAtMs,
        lastError: null,
        createdAtMs: 1000,
        updatedAtMs: 1000,
      );
      await env.repo.insertImportJob(job);
      return job;
    }

    test('PENDING job resumes copying, verifying and deleting', () async {
      final fake = await env.addAsset('pending1');
      final job = await insertJob(
        'pending1',
        ImportJobState.pending,
        sourceSize: fake.asset.sizeBytes,
        sourceModifiedAtMs: fake.asset.modifiedAtMs,
      );
      final outcomes = await env.makeService().resumeOpenJobs();
      expect(outcomes, hasLength(1));
      expect(outcomes.single.jobId, job.id);
      expect(outcomes.single.state, ImportJobState.done);
      expect(env.repo.items, hasLength(1));
      expect(env.media.assets.containsKey('pending1'), isFalse);
    });

    test('PENDING job whose source vanished fails cleanly', () async {
      await insertJob('ghost', ImportJobState.pending);
      final outcomes = await env.makeService().resumeOpenJobs();
      expect(outcomes.single.state, ImportJobState.failed);
      expect(env.repo.items, isEmpty);
    });

    test('COPIED job verifies and deletes original', () async {
      final fake = await env.addAsset('copied1');
      final bytes = await fake.file!.readAsBytes();
      final item = await env.putItem(
        kind: ItemKind.photo,
        bytes: bytes,
        thumbBytes: fake.thumbnail,
      );
      final job = await insertJob(
        'copied1',
        ImportJobState.copied,
        itemId: item.id,
        sourceSize: fake.asset.sizeBytes,
        sourceModifiedAtMs: fake.asset.modifiedAtMs,
      );

      final outcomes = await env.makeService().resumeOpenJobs();

      expect(outcomes.single.state, ImportJobState.done);
      expect(env.media.assets.containsKey('copied1'), isFalse);
      final stored = (await env.repo.getItem(item.id))!;
      expect(
        await env.blobStore.readBlobBytes(item: stored, isThumb: false),
        bytes,
      );
      expect((await env.repo.getImportJob(job.id))!.state, ImportJobState.done);
    });

    test('COPIED job with corrupt blob fails and shreds the copy', () async {
      final fake = await env.addAsset('copiedbad');
      final bytes = await fake.file!.readAsBytes();
      final item = await env.putItem(kind: ItemKind.photo, bytes: bytes);
      // Corrupt one byte of the encrypted blob.
      final blob = File('${env.location.blobsDir.path}/${item.blobFile}');
      final data = await blob.readAsBytes();
      data[data.length - 10] ^= 0xFF;
      await blob.writeAsBytes(data, flush: true);
      final job = await insertJob(
        'copiedbad',
        ImportJobState.copied,
        itemId: item.id,
        sourceSize: fake.asset.sizeBytes,
        sourceModifiedAtMs: fake.asset.modifiedAtMs,
      );

      final outcomes = await env.makeService().resumeOpenJobs();

      expect(outcomes.single.state, ImportJobState.failed);
      expect(await env.repo.getItem(item.id), isNull);
      expect(await blob.exists(), isFalse);
      expect(env.media.assets.containsKey('copiedbad'), isTrue);
      expect(env.media.requestDeletionCalls, 0);
      final updated = (await env.repo.getImportJob(job.id))!;
      expect(updated.state, ImportJobState.failed);
      expect(updated.itemId, isNull);
    });

    test(
      'COPIED job with missing item row fails without deleting original',
      () async {
        final fake = await env.addAsset('copiedmissing');
        await insertJob(
          'copiedmissing',
          ImportJobState.copied,
          itemId: 'no-such-item',
          sourceSize: fake.asset.sizeBytes,
          sourceModifiedAtMs: fake.asset.modifiedAtMs,
        );
        final outcomes = await env.makeService().resumeOpenJobs();
        expect(outcomes.single.state, ImportJobState.failed);
        expect(env.media.requestDeletionCalls, 0);
        expect(env.media.assets.containsKey('copiedmissing'), isTrue);
      },
    );

    test('VERIFIED job requests deletion', () async {
      final fake = await env.addAsset('verified1');
      final item = await env.putItem(
        kind: ItemKind.photo,
        bytes: await fake.file!.readAsBytes(),
      );
      final job = await insertJob(
        'verified1',
        ImportJobState.verified,
        itemId: item.id,
        sourceSize: fake.asset.sizeBytes,
        sourceModifiedAtMs: fake.asset.modifiedAtMs,
      );
      final outcomes = await env.makeService().resumeOpenJobs();
      expect(outcomes.single.state, ImportJobState.done);
      expect(env.media.requestDeletionCalls, 1);
      expect((await env.repo.getImportJob(job.id))!.state, ImportJobState.done);
    });

    test(
      'DELETE_REQUESTED resumes: denied again -> KEPT, gone -> DONE',
      () async {
        final fake = await env.addAsset('dr1');
        final item = await env.putItem(
          kind: ItemKind.photo,
          bytes: await fake.file!.readAsBytes(),
        );
        await insertJob(
          'dr1',
          ImportJobState.deleteRequested,
          itemId: item.id,
          sourceSize: fake.asset.sizeBytes,
          sourceModifiedAtMs: fake.asset.modifiedAtMs,
        );
        env.media.deletionOutcome = DeleteOutcome.denied;
        var outcomes = await env.makeService().resumeOpenJobs();
        expect(outcomes.single.state, ImportJobState.kept);

        // Second scenario: original already gone when resuming.
        final env2 = await _TestEnv.create();
        try {
          await env2.addAsset('dr2');
          final item2 = await env2.putItem(
            kind: ItemKind.photo,
            bytes: Uint8List(100),
          );
          await env2.repo.insertImportJob(
            ImportJob(
              id: 'job2',
              sourceMediaId: 'dr2',
              itemId: item2.id,
              state: ImportJobState.deleteRequested,
              attempts: 1,
              sourceSize: 100,
              sourceModifiedAtMs: null,
              lastError: null,
              createdAtMs: 1,
              updatedAtMs: 1,
            ),
          );
          final service2 = env2.makeService();
          env2.media.assets.remove('dr2');
          outcomes = await service2.resumeOpenJobs();
          expect(outcomes.single.state, ImportJobState.done);
        } finally {
          await env2.dispose();
        }
      },
    );

    test('terminal jobs are not resumed', () async {
      for (final state in [
        ImportJobState.done,
        ImportJobState.kept,
        ImportJobState.skipped,
        ImportJobState.failed,
      ]) {
        await insertJob('t-${state.name}', state);
      }
      final outcomes = await env.makeService().resumeOpenJobs();
      expect(outcomes, isEmpty);
      expect(env.media.requestDeletionCalls, 0);
    });

    test('multiple VERIFIED jobs resume with one batch deletion', () async {
      for (final id in ['rv1', 'rv2', 'rv3']) {
        final fake = await env.addAsset(id);
        final item = await env.putItem(
          kind: ItemKind.photo,
          bytes: await fake.file!.readAsBytes(),
        );
        await insertJob(
          id,
          ImportJobState.verified,
          itemId: item.id,
          sourceSize: fake.asset.sizeBytes,
          sourceModifiedAtMs: fake.asset.modifiedAtMs,
        );
      }

      final outcomes = await env.makeService().resumeOpenJobs();

      expect(outcomes, hasLength(3));
      expect(outcomes.map((o) => o.state), everyElement(ImportJobState.done));
      expect(env.media.requestDeletionCalls, 1);
      expect(env.media.deletionBatches.single.toSet(), {'rv1', 'rv2', 'rv3'});
      expect(env.media.assets, isEmpty);
    });

    test('pending job resume respects keep-originals preference', () async {
      env.repo.settings[ImportService.deleteOriginalsSettingKey] = 'false';
      final fake = await env.addAsset('resume-keep');
      final job = await insertJob(
        'resume-keep',
        ImportJobState.pending,
        sourceSize: fake.asset.sizeBytes,
        sourceModifiedAtMs: fake.asset.modifiedAtMs,
      );

      final outcomes = await env.makeService().resumeOpenJobs();

      expect(outcomes.single.state, ImportJobState.kept);
      expect(env.media.requestDeletionCalls, 0);
      expect(env.media.assets.containsKey('resume-keep'), isTrue);
      expect((await env.repo.getImportJob(job.id))!.state, ImportJobState.kept);
    });
  });
}
