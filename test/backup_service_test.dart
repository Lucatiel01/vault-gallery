import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/core/crypto/crypto_exceptions.dart';
import 'package:vault_gallery/core/crypto/vault_crypto.dart';
import 'package:vault_gallery/core/crypto/vault_header.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/backup_service.dart';

class _FakeBackupPlatform implements BackupPlatform {
  String? exportUri;
  String? backupSourceDirectory;
  bool failImport = false;
  String? lastSuggestedName;

  @override
  Future<String?> pickExportFile({required String suggestedName}) async {
    lastSuggestedName = suggestedName;
    return exportUri;
  }

  @override
  Future<String?> pickBackupFile() async => backupSourceDirectory;

  @override
  Future<void> exportVault({
    required String sourceVaultPath,
    required String destinationUri,
  }) async {}

  @override
  Future<void> verifyExportedArchive({required String fileUri}) async {}

  @override
  Future<void> importVault({
    required String sourceUri,
    required String destinationPath,
  }) async {
    if (failImport) throw StateError('copy failed');
    final source = Directory(sourceUri);
    if (!await source.exists()) throw StateError('missing source');
    await for (final entity in source.list(recursive: true)) {
      final rel = p.relative(entity.path, from: source.path);
      final destPath = p.join(destinationPath, rel);
      if (entity is Directory) {
        await Directory(destPath).create(recursive: true);
      } else if (entity is File) {
        await File(destPath).parent.create(recursive: true);
        await entity.copy(destPath);
      }
    }
  }
}

void main() {
  late Directory temp;
  late VaultStore store;
  late _FakeBackupPlatform platform;
  late BackupService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('vg_backup_test_');
    store = VaultStore(Directory(p.join(temp.path, 'vaults')));
    platform = _FakeBackupPlatform();
    service = BackupService(platform: platform, store: store);
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  Future<Directory> createBackupSource({bool validHeader = true}) async {
    final src = Directory(p.join(temp.path, 'backup-source'));
    await Directory(p.join(src.path, 'blobs')).create(recursive: true);
    await Directory(p.join(src.path, 'thumbs')).create(recursive: true);
    if (validHeader) {
      final created = await VaultCrypto().createVault(
        password: 'correct horse battery staple',
        kdfParams: KdfParams.forTesting(),
      );
      await File(
        p.join(src.path, 'header.bin'),
      ).writeAsBytes(created.header.toBytes(), flush: true);
    } else {
      await File(
        p.join(src.path, 'header.bin'),
      ).writeAsBytes(List.filled(10, 1), flush: true);
    }
    await File(
      p.join(src.path, 'vault.db'),
    ).writeAsBytes(List.filled(64, 7), flush: true);
    await File(
      p.join(src.path, 'blobs', 'a.enc'),
    ).writeAsBytes([1, 2, 3], flush: true);
    await File(
      p.join(src.path, 'thumbs', 'b.enc'),
    ).writeAsBytes([4, 5, 6], flush: true);
    return src;
  }

  group('BackupService.restoreVault', () {
    test('returns null when the picker is cancelled', () async {
      expect(await service.restoreVault(), isNull);
      expect(await store.listVaults(), isEmpty);
    });

    test('restores a valid backup into a new random vault folder', () async {
      final src = await createBackupSource();
      platform.backupSourceDirectory = src.path;

      final location = await service.restoreVault();

      expect(location, isNotNull);
      final vaults = await store.listVaults();
      expect(vaults, hasLength(1));
      expect(vaults.single.folderId, location!.folderId);
      expect(await location.headerFile.exists(), isTrue);
      expect(await location.dbFile.exists(), isTrue);
      expect(
        await File(p.join(location.blobsDir.path, 'a.enc')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(location.thumbsDir.path, 'b.enc')).exists(),
        isTrue,
      );
      // Header parses and can be unlocked.
      final header = await store.readHeader(location);
      expect(header.vaultId.length, VaultHeader.vaultIdLength);
      final unlocked = await VaultCrypto().unlockWithPassword(
        header: header,
        password: 'correct horse battery staple',
      );
      expect(unlocked.masterKey.length, 32);
    });

    test('rejects a backup with an invalid header and cleans up', () async {
      final src = await createBackupSource(validHeader: false);
      platform.backupSourceDirectory = src.path;

      await expectLater(
        service.restoreVault(),
        throwsA(isA<VaultFormatException>()),
      );
      expect(await store.listVaults(), isEmpty);
      final leftovers =
          await Directory(p.join(temp.path, 'vaults')).list().toList();
      expect(leftovers, isEmpty);
    });

    test('rejects a backup missing required files and cleans up', () async {
      final src = await createBackupSource();
      await File(p.join(src.path, 'vault.db')).delete();
      platform.backupSourceDirectory = src.path;

      await expectLater(
        service.restoreVault(),
        throwsA(isA<VaultFormatException>()),
      );
      expect(await store.listVaults(), isEmpty);
    });

    test('cleans up when the platform copy fails', () async {
      final src = await createBackupSource();
      platform.backupSourceDirectory = src.path;
      platform.failImport = true;

      await expectLater(service.restoreVault(), throwsA(isA<StateError>()));
      expect(await store.listVaults(), isEmpty);
    });
  });
}
