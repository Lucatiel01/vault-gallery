import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/core/crypto/item_key_codec.dart';
import 'package:vault_gallery/core/crypto/key_hierarchy.dart';
import 'package:vault_gallery/core/crypto/secure_bytes.dart';
import 'package:vault_gallery/data/blob_store.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/export_service.dart';
import 'package:vault_gallery/domain/models.dart';

class _FakeExportPlatform implements ExportPlatform {
  bool cancel = false;
  bool failCopy = false;
  String? suggestedName;
  String? mimeType;
  String? destinationUri;
  Uint8List? copiedBytes;

  @override
  Future<String?> pickExportFile({
    required String suggestedName,
    required String mimeType,
  }) async {
    this.suggestedName = suggestedName;
    this.mimeType = mimeType;
    if (cancel) return null;
    destinationUri = 'content://export/1';
    return destinationUri;
  }

  @override
  Future<void> copyFileToUri({
    required String sourcePath,
    required String destinationUri,
  }) async {
    if (failCopy) throw const FileSystemException('copy failed');
    copiedBytes = await File(sourcePath).readAsBytes();
  }
}

void main() {
  late Directory root;
  late VaultLocation location;
  late Uint8List vaultId;
  late VaultSubkeys subkeys;
  late BlobStore blobStore;
  late Directory tempDir;
  late _FakeExportPlatform platform;
  var nextId = 0;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vg_export_test_');
    location = VaultLocation(
      folderId: 'vault',
      directory: Directory(p.join(root.path, 'vault')),
    );
    await location.blobsDir.create(recursive: true);
    await location.thumbsDir.create(recursive: true);
    vaultId = randomBytes(16);
    subkeys = await KeyDerivation.deriveSubkeys(
      masterKey: randomBytes(32),
      vaultId: vaultId,
    );
    blobStore = BlobStore(
      location: location,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
    );
    tempDir = Directory(p.join(root.path, 'tmp'));
    platform = _FakeExportPlatform();
  });

  tearDown(() async {
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  ExportService makeService() => ExportService(
    platform: platform,
    tempDir: tempDir,
    clock: () => DateTime.utc(2026, 6, 1, 12),
  );

  Future<VaultItem> putItem({
    required ItemKind kind,
    required String title,
    String? mimeType,
    required Uint8List bytes,
  }) async {
    final id = 'item-${++nextId}';
    final itemKey = randomBytes(32);
    final wrapped = await ItemKeyCodec.wrap(
      itemKey: itemKey,
      wrapKey: subkeys.wrapKey,
      vaultId: vaultId,
      itemId: id,
    );
    final write = await blobStore.writeEncryptedBytes(
      plaintext: bytes,
      itemKey: itemKey,
      isThumb: false,
    );
    return VaultItem(
      id: id,
      kind: kind,
      title: title,
      mimeType: mimeType,
      sizeBytes: bytes.length,
      sha256: write.sha256,
      width: null,
      height: null,
      durationMs: null,
      takenAtMs: null,
      importedAtMs: 1000,
      isFavorite: false,
      trashedAtMs: null,
      fileKeyWrapped: wrapped,
      blobFile: write.fileName,
      thumbFile: null,
    );
  }

  test('exports a decrypted photo copy and removes the temp file', () async {
    final bytes = Uint8List.fromList(List.generate(5000, (i) => i % 251));
    final item = await putItem(
      kind: ItemKind.photo,
      title: 'IMG_1234.jpg',
      mimeType: 'image/jpeg',
      bytes: bytes,
    );

    final outcome = await makeService().exportItem(
      blobStore: blobStore,
      item: item,
    );

    expect(outcome, ExportOutcome.saved);
    expect(platform.suggestedName, 'IMG_1234.jpg');
    expect(platform.mimeType, 'image/jpeg');
    expect(platform.copiedBytes, bytes);
    expect(
      await tempDir.exists() ? await tempDir.list().toList() : const [],
      isEmpty,
      reason: 'plaintext temp file must be removed after export',
    );
  });

  test('exports a note as UTF-8 text with sanitized filename', () async {
    final body = Uint8List.fromList(utf8.encode('Zürich → Kyoto\nline two ✓'));
    final item = await putItem(
      kind: ItemKind.note,
      title: 'Trip: ideas?',
      mimeType: 'text/plain; charset=utf-8',
      bytes: body,
    );

    final outcome = await makeService().exportItem(
      blobStore: blobStore,
      item: item,
    );

    expect(outcome, ExportOutcome.saved);
    expect(platform.suggestedName, 'Trip_ ideas_.txt');
    expect(platform.mimeType, 'text/plain');
    expect(utf8.decode(platform.copiedBytes!), 'Zürich → Kyoto\nline two ✓');
  });

  test('cancelling the picker returns cancelled and copies nothing', () async {
    final item = await putItem(
      kind: ItemKind.video,
      title: 'clip',
      mimeType: 'video/x-matroska',
      bytes: Uint8List.fromList([1, 2, 3, 4]),
    );
    platform.cancel = true;

    final outcome = await makeService().exportItem(
      blobStore: blobStore,
      item: item,
    );

    expect(outcome, ExportOutcome.cancelled);
    expect(platform.suggestedName, 'clip.mkv');
    expect(platform.mimeType, 'video/x-matroska');
    expect(platform.copiedBytes, isNull);
    expect(
      await tempDir.exists() ? await tempDir.list().toList() : const [],
      isEmpty,
    );
  });

  test('platform copy failure returns failed', () async {
    final item = await putItem(
      kind: ItemKind.photo,
      title: 'pic',
      mimeType: 'image/png',
      bytes: Uint8List.fromList([9, 8, 7]),
    );
    platform.failCopy = true;

    final outcome = await makeService().exportItem(
      blobStore: blobStore,
      item: item,
    );

    expect(outcome, ExportOutcome.failed);
    expect(platform.suggestedName, 'pic.png');
  });

  test('derives extension and MIME type from metadata when missing', () async {
    final base = await putItem(
      kind: ItemKind.video,
      title: 'recording',
      mimeType: 'video/x-matroska',
      bytes: Uint8List.fromList([1]),
    );
    expect(ExportService.exportExtensionFor(base), 'mkv');
    expect(ExportService.exportMimeFor(base, 'mkv'), 'video/x-matroska');

    final photo = base.copyWith(title: 'Unknown', mimeType: 'image/png');
    expect(ExportService.exportExtensionFor(photo), 'png');

    final note = await putItem(
      kind: ItemKind.note,
      title: 'Note',
      mimeType: null,
      bytes: Uint8List.fromList([2]),
    );
    expect(ExportService.exportExtensionFor(note), 'txt');
    expect(ExportService.exportMimeFor(note, 'txt'), 'text/plain');
  });
}
