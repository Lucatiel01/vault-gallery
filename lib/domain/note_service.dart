import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../core/crypto/item_key_codec.dart';
import '../core/crypto/secure_bytes.dart';
import '../data/blob_store.dart';
import 'models.dart';
import 'repositories.dart';

/// Create/read/update encrypted text notes (body stored as an encrypted blob,
/// title in the encrypted DB).
class NoteService {
  final VaultRepository repository;
  final BlobStore blobStore;
  final String Function() newId;
  final DateTime Function() clock;

  NoteService({
    required this.repository,
    required this.blobStore,
    String Function()? newId,
    DateTime Function()? clock,
  }) : newId = newId ?? const Uuid().v4,
       clock = clock ?? DateTime.now;

  Future<VaultItem> createNote({
    required String title,
    required String body,
  }) async {
    final itemId = newId();
    final itemKey = randomBytes(32);
    try {
      final wrapped = await ItemKeyCodec.wrap(
        itemKey: itemKey,
        wrapKey: blobStore.wrapKey,
        vaultId: blobStore.vaultId,
        itemId: itemId,
      );
      final bodyBytes = Uint8List.fromList(utf8.encode(body));
      final write = await blobStore.writeEncryptedBytes(
        plaintext: bodyBytes,
        itemKey: itemKey,
        isThumb: false,
      );
      final now = clock().millisecondsSinceEpoch;
      final item = VaultItem(
        id: itemId,
        kind: ItemKind.note,
        title: _normalizeTitle(title),
        mimeType: 'text/plain; charset=utf-8',
        sizeBytes: write.plaintextLength,
        sha256: write.sha256,
        width: null,
        height: null,
        durationMs: null,
        takenAtMs: null,
        importedAtMs: now,
        isFavorite: false,
        trashedAtMs: null,
        fileKeyWrapped: wrapped,
        blobFile: write.fileName,
        thumbFile: null,
        pinned: false,
        updatedAtMs: now,
      );
      try {
        await repository.insertItem(item);
      } catch (_) {
        await blobStore.deleteBlob(write.fileName, isThumb: false);
        rethrow;
      }
      return item;
    } finally {
      wipeBytes(itemKey);
    }
  }

  Future<String> readNoteBody(VaultItem item) async {
    final bytes = await blobStore.readBlobBytes(item: item, isThumb: false);
    return utf8.decode(bytes);
  }

  Future<VaultItem> updateNote(
    VaultItem item, {
    required String title,
    required String body,
  }) async {
    final itemKey = await blobStore.unwrapItemKey(item);
    try {
      final bodyBytes = Uint8List.fromList(utf8.encode(body));
      final write = await blobStore.writeEncryptedBytes(
        plaintext: bodyBytes,
        itemKey: itemKey,
        isThumb: false,
      );
      final updated = item.copyWith(
        title: _normalizeTitle(title),
        sizeBytes: write.plaintextLength,
        sha256: write.sha256,
        blobFile: write.fileName,
        updatedAtMs: clock().millisecondsSinceEpoch,
      );
      try {
        await repository.updateItem(updated);
      } catch (_) {
        await blobStore.deleteBlob(write.fileName, isThumb: false);
        rethrow;
      }
      // Only after the row points at the new blob do we unlink the old one.
      try {
        await blobStore.deleteBlob(item.blobFile, isThumb: false);
      } catch (_) {
        // Orphan sweep cleans it later.
      }
      return updated;
    } finally {
      wipeBytes(itemKey);
    }
  }

  String _normalizeTitle(String title) {
    final trimmed = title.trim();
    return trimmed.isEmpty ? 'Untitled note' : trimmed;
  }
}
