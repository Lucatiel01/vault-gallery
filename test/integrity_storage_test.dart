import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/core/crypto/item_key_codec.dart';
import 'package:vault_gallery/core/crypto/key_hierarchy.dart';
import 'package:vault_gallery/core/crypto/secure_bytes.dart';
import 'package:vault_gallery/data/blob_store.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/models.dart';
import 'package:vault_gallery/domain/storage_stats.dart';
import 'package:vault_gallery/domain/vault_integrity.dart';

import 'support/fakes.dart';

class _Env {
  final Directory root;
  final VaultLocation location;
  final Uint8List vaultId;
  final VaultSubkeys subkeys;
  final BlobStore blobStore;
  final FakeVaultRepository repo;
  final Directory videoTempDir;
  var _id = 0;

  _Env._({
    required this.root,
    required this.location,
    required this.vaultId,
    required this.subkeys,
    required this.blobStore,
    required this.repo,
    required this.videoTempDir,
  });

  static Future<_Env> create() async {
    final root = await Directory.systemTemp.createTemp('vg_integrity_test_');
    final location = VaultLocation(
      folderId: 'vault',
      directory: Directory(p.join(root.path, 'vault')),
    );
    await location.blobsDir.create(recursive: true);
    await location.thumbsDir.create(recursive: true);
    final videoTempDir = Directory(p.join(root.path, 'vault_tmp'));
    await videoTempDir.create(recursive: true);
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
      videoTempDir: videoTempDir,
    );
  }

  Future<VaultItem> putItem({
    required Uint8List bytes,
    Uint8List? thumbBytes,
    int? trashedAtMs,
    String kind = 'photo',
  }) async {
    final id = 'item-${++_id}';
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
      kind: ItemKind.fromDb(kind),
      title: 'Title $id',
      mimeType: 'image/jpeg',
      sizeBytes: bytes.length,
      sha256: original.sha256,
      width: 10,
      height: 10,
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

Future<void> _flipByte(File file) async {
  final data = await file.readAsBytes();
  data[data.length - 1] ^= 0xFF;
  await file.writeAsBytes(data, flush: true);
}

void main() {
  late _Env env;

  setUp(() async {
    env = await _Env.create();
  });

  tearDown(() async {
    await env.dispose();
  });

  group('verifyVaultIntegrity', () {
    test('clean vault reports every original and thumbnail verified', () async {
      await env.putItem(bytes: Uint8List(1500), thumbBytes: Uint8List(40));
      await env.putItem(bytes: Uint8List(900));
      await env.putItem(
        bytes: Uint8List(300),
        thumbBytes: Uint8List(20),
        trashedAtMs: 500,
      );
      final progress = <(int, int)>[];

      final report = await verifyVaultIntegrity(
        repository: env.repo,
        blobStore: env.blobStore,
        onProgress: (checked, total) => progress.add((checked, total)),
      );

      expect(report.isClean, isTrue);
      expect(report.checkedItems, 3);
      expect(report.verifiedOriginals, 3);
      expect(report.verifiedThumbnails, 2);
      expect(report.issues, isEmpty);
      expect(progress.first, (0, 3));
      expect(progress.last, (3, 3));
    });

    test('empty vault verifies cleanly', () async {
      final report = await verifyVaultIntegrity(
        repository: env.repo,
        blobStore: env.blobStore,
      );
      expect(report.isClean, isTrue);
      expect(report.checkedItems, 0);
    });

    test(
      'corrupted original is reported and other files still verified',
      () async {
        final bad = await env.putItem(
          bytes: Uint8List.fromList(List.generate(2000, (i) => i % 251)),
          thumbBytes: Uint8List(40),
        );
        await env.putItem(bytes: Uint8List(500));
        await _flipByte(env.location.blobFile(bad.blobFile));

        final report = await verifyVaultIntegrity(
          repository: env.repo,
          blobStore: env.blobStore,
        );

        expect(report.isClean, isFalse);
        expect(report.checkedItems, 2);
        expect(report.verifiedOriginals, 1);
        // The thumbnail of the bad-original item is still readable.
        expect(report.verifiedThumbnails, 1);
        expect(report.issues, hasLength(1));
        expect(report.issues.single.itemId, bad.id);
        expect(report.issues.single.title, bad.title);
        expect(
          report.issues.single.reasons.single,
          contains('Original failed'),
        );
      },
    );

    test('corrupted thumbnail is reported separately', () async {
      final item = await env.putItem(
        bytes: Uint8List(300),
        thumbBytes: Uint8List(30),
      );
      await _flipByte(env.location.thumbFile(item.thumbFile!));

      final report = await verifyVaultIntegrity(
        repository: env.repo,
        blobStore: env.blobStore,
      );

      expect(report.isClean, isFalse);
      expect(report.verifiedOriginals, 1);
      expect(report.verifiedThumbnails, 0);
      expect(report.issues.single.itemId, item.id);
      expect(report.issues.single.reasons.single, contains('Thumbnail failed'));
    });

    test('missing blob file is reported', () async {
      final item = await env.putItem(bytes: Uint8List(300));
      await env.location.blobFile(item.blobFile).delete();

      final report = await verifyVaultIntegrity(
        repository: env.repo,
        blobStore: env.blobStore,
      );

      expect(report.isClean, isFalse);
      expect(report.issues.single.itemId, item.id);
      expect(
        report.issues.single.reasons.single,
        contains('missing or unreadable'),
      );
    });
  });

  group('BlobStore.decryptToFile (parallel playback path)', () {
    test('large blob decrypts identically through parallel workers', () async {
      final bytes = Uint8List.fromList(
        List.generate(600000, (i) => (i * 31 + 7) % 251),
      );
      final item = await env.putItem(bytes: bytes);
      final dest = File(
        '${env.videoTempDir.path}${Platform.pathSeparator}playback.mp4',
      );
      await env.blobStore.decryptToFile(item: item, destination: dest);
      expect(await dest.readAsBytes(), bytes);

      // Corrupting the encrypted blob fails authentication and removes the
      // partial plaintext destination.
      final blobFile = env.location.blobFile(item.blobFile);
      final corrupted = Uint8List.fromList(await blobFile.readAsBytes());
      corrupted[corrupted.length - 3] ^= 0xFF;
      await blobFile.writeAsBytes(corrupted, flush: true);
      final dest2 = File(
        '${env.videoTempDir.path}${Platform.pathSeparator}playback2.mp4',
      );
      await expectLater(
        env.blobStore.decryptToFile(item: item, destination: dest2),
        throwsA(isA<Exception>()),
      );
      expect(await dest2.exists(), isFalse);
    });
  });

  group('computeStorageStats', () {
    test('separates originals, thumbnails, trash, database and temp', () async {
      final active = await env.putItem(
        bytes: Uint8List(1200),
        thumbBytes: Uint8List(60),
      );
      final trashed = await env.putItem(
        bytes: Uint8List(800),
        thumbBytes: Uint8List(30),
        trashedAtMs: 500,
      );

      final activeBlobLen =
          await env.location.blobFile(active.blobFile).length();
      final activeThumbLen =
          await env.location.thumbFile(active.thumbFile!).length();
      final trashBlobLen =
          await env.location.blobFile(trashed.blobFile).length();
      final trashThumbLen =
          await env.location.thumbFile(trashed.thumbFile!).length();

      await env.location.dbFile.writeAsBytes(Uint8List(4096), flush: true);
      await File(
        '${env.location.dbFile.path}-wal',
      ).writeAsBytes(Uint8List(100), flush: true);
      await File(
        '${env.videoTempDir.path}${Platform.pathSeparator}video.mp4',
      ).writeAsBytes(Uint8List(777), flush: true);

      final stats = await computeStorageStats(
        repository: env.repo,
        location: env.location,
        videoTempDir: env.videoTempDir,
      );

      expect(stats.originalsBytes, activeBlobLen);
      expect(stats.thumbnailsBytes, activeThumbLen);
      expect(stats.trashBytes, trashBlobLen + trashThumbLen);
      expect(stats.databaseBytes, 4196);
      expect(stats.tempBytes, 777);
      expect(
        stats.totalBytes,
        activeBlobLen +
            activeThumbLen +
            trashBlobLen +
            trashThumbLen +
            4196 +
            777,
      );
    });

    test('empty vault with no temp or db files reports zeroes', () async {
      final stats = await computeStorageStats(
        repository: env.repo,
        location: env.location,
        videoTempDir: env.videoTempDir,
      );
      expect(stats.totalBytes, 0);
    });
  });
}
