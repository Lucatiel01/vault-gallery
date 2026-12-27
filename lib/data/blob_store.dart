import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../core/crypto/blob_cipher.dart';
import '../core/crypto/crypto_exceptions.dart';
import '../core/crypto/item_key_codec.dart';
import '../core/crypto/secure_bytes.dart';
import '../domain/models.dart';
import 'vault_store.dart';

class BlobWriteResult {
  final String fileName;
  final Uint8List blobId;
  final Uint8List sha256;
  final int plaintextLength;
  final int chunkCount;

  const BlobWriteResult({
    required this.fileName,
    required this.blobId,
    required this.sha256,
    required this.plaintextLength,
    required this.chunkCount,
  });
}

/// Encrypted blob storage inside one unlocked vault.
///
/// All writes go to `<name>.part`, are flushed, and are then renamed into
/// place so a crash never leaves a partial file under a live name.
class BlobStore {
  final VaultLocation location;
  final SecretKey wrapKey;
  final Uint8List vaultId;

  BlobStore({
    required this.location,
    required this.wrapKey,
    required this.vaultId,
  });

  static ({String fileName, Uint8List blobId}) newBlobIdentity() {
    final id = randomBytes(BlobCipher.blobIdLength);
    return (fileName: '${bytesToHex(id)}.enc', blobId: id);
  }

  Uint8List blobIdFromFileName(String fileName) {
    final base = p.basename(fileName);
    if (!base.endsWith('.enc')) {
      throw const VaultFormatException('Invalid blob file name');
    }
    final id = hexToBytes(base.substring(0, base.length - 4));
    if (id == null || id.length != BlobCipher.blobIdLength) {
      throw const VaultFormatException('Invalid blob file name');
    }
    return id;
  }

  Future<Uint8List> unwrapItemKey(VaultItem item) {
    return ItemKeyCodec.unwrap(
      wrapped: item.fileKeyWrapped,
      wrapKey: wrapKey,
      vaultId: vaultId,
      itemId: item.id,
    );
  }

  /// Encrypts [source] into blobs/. Returns metadata for the new item row.
  Future<BlobWriteResult> writeOriginalFile({
    required File source,
    required Uint8List itemKey,
  }) async {
    final identity = newBlobIdentity();
    await location.blobsDir.create(recursive: true);
    final finalFile = location.blobFile(identity.fileName);
    final partFile = File('${finalFile.path}.part');
    final sourcePath = source.path;
    final partPath = partFile.path;
    final blobId = identity.blobId;
    try {
      // Chunk encryption/hashing runs in a background isolate so importing a
      // large video never blocks the UI / progress updates.
      final result = await Isolate.run(
        () => BlobCipher.encryptFile(
          source: File(sourcePath),
          destination: File(partPath),
          keyBytes: itemKey,
          blobId: blobId,
          domain: BlobDomain.original,
        ),
      );
      await partFile.rename(finalFile.path);
      return BlobWriteResult(
        fileName: identity.fileName,
        blobId: blobId,
        sha256: result.sha256,
        plaintextLength: result.plaintextLength,
        chunkCount: result.chunkCount,
      );
    } catch (_) {
      if (await partFile.exists()) {
        await partFile.delete();
      }
      rethrow;
    }
  }

  /// Encrypts small content (thumbnails, note bodies) into bytes files.
  Future<BlobWriteResult> writeEncryptedBytes({
    required Uint8List plaintext,
    required Uint8List itemKey,
    required bool isThumb,
  }) async {
    final identity = newBlobIdentity();
    final dir = isThumb ? location.thumbsDir : location.blobsDir;
    await dir.create(recursive: true);
    final fileName = identity.fileName;
    final partFile = File(p.join(dir.path, '$fileName.part'));
    final finalFile = File(p.join(dir.path, fileName));
    try {
      final encrypted = await BlobCipher.encryptBytes(
        plaintext: plaintext,
        keyBytes: itemKey,
        blobId: identity.blobId,
        domain: isThumb ? BlobDomain.thumb : BlobDomain.original,
      );
      await partFile.writeAsBytes(encrypted.data, flush: true);
      await partFile.rename(finalFile.path);
      return BlobWriteResult(
        fileName: fileName,
        blobId: identity.blobId,
        sha256: encrypted.sha256,
        plaintextLength: encrypted.plaintextLength,
        chunkCount: encrypted.chunkCount,
      );
    } catch (_) {
      if (await partFile.exists()) {
        await partFile.delete();
      }
      rethrow;
    }
  }

  /// Full read-back verification: decrypts every chunk and checks the SHA-256.
  /// Runs in a background isolate (large files must not freeze the UI).
  Future<BlobFileResult> verifyOriginal(VaultItem item) async {
    final sourcePath = location.blobFile(item.blobFile).path;
    final blobId = blobIdFromFileName(item.blobFile);
    final expectedSha = item.sha256;
    final key = await unwrapItemKey(item);
    try {
      return await Isolate.run(
        () => BlobCipher.decryptFile(
          source: File(sourcePath),
          keyBytes: key,
          blobId: blobId,
          domain: BlobDomain.original,
          expectedSha256: expectedSha,
        ),
      );
    } finally {
      wipeBytes(key);
    }
  }

  Future<Uint8List> readBlobBytes({
    required VaultItem item,
    required bool isThumb,
  }) async {
    final fileName = isThumb ? item.thumbFile : item.blobFile;
    if (fileName == null) {
      throw const VaultFormatException('No thumbnail for this item');
    }
    final file =
        isThumb ? location.thumbFile(fileName) : location.blobFile(fileName);
    final data = await file.readAsBytes();
    final key = await unwrapItemKey(item);
    final blobId = blobIdFromFileName(fileName);
    final domain = isThumb ? BlobDomain.thumb : BlobDomain.original;
    final expectedSha = isThumb ? null : item.sha256;
    try {
      // Small blobs (thumbnails, notes) decrypt inline; full-size photos are
      // decrypted in a background isolate.
      if (!isThumb && data.length >= 128 * 1024) {
        final decrypted = await Isolate.run(
          () => BlobCipher.decryptBytes(
            data: data,
            keyBytes: key,
            blobId: blobId,
            domain: domain,
            expectedSha256: expectedSha,
          ),
        );
        return decrypted.data;
      }
      final decrypted = await BlobCipher.decryptBytes(
        data: data,
        keyBytes: key,
        blobId: blobId,
        domain: domain,
        expectedSha256: expectedSha,
      );
      return decrypted.data;
    } finally {
      wipeBytes(key);
    }
  }

  /// Decrypts an original blob to [destination] for temporary video playback.
  /// Callers are responsible for deleting [destination].
  ///
  /// Large files (> ~512 KiB) are decrypted by parallel worker isolates that
  /// write disjoint chunk ranges directly into the destination file; smaller
  /// files use a single background isolate. GCM authentication is verified for
  /// every chunk either way.
  Future<BlobFileResult> decryptToFile({
    required VaultItem item,
    required File destination,
  }) async {
    final sourcePath = location.blobFile(item.blobFile).path;
    final destinationPath = destination.path;
    final blobId = blobIdFromFileName(item.blobFile);
    final expectedSha = item.sha256;
    final key = await unwrapItemKey(item);
    try {
      final chunkCount = BlobCipher.chunkCountFor(item.sizeBytes);
      final workers = math.min(4, Platform.numberOfProcessors);
      if (chunkCount >= 8 && workers > 1) {
        try {
          await BlobCipher.decryptFileParallel(
            source: File(sourcePath),
            destination: File(destinationPath),
            keyBytes: key,
            blobId: blobId,
            domain: BlobDomain.original,
            workers: workers,
          );
        } catch (_) {
          try {
            final partial = File(destinationPath);
            if (await partial.exists()) await partial.delete();
          } catch (_) {}
          rethrow;
        }
        return BlobFileResult(
          sha256: Uint8List(0),
          plaintextLength: item.sizeBytes,
          chunkCount: chunkCount,
        );
      }
      return await Isolate.run(
        () => BlobCipher.decryptFile(
          source: File(sourcePath),
          destination: File(destinationPath),
          keyBytes: key,
          blobId: blobId,
          domain: BlobDomain.original,
          expectedSha256: expectedSha,
        ),
      );
    } finally {
      wipeBytes(key);
    }
  }

  Future<void> deleteBlob(String fileName, {required bool isThumb}) async {
    final file =
        isThumb ? location.thumbFile(fileName) : location.blobFile(fileName);
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Removes leftover `.part` files. Only safe at startup/lock when no import
  /// is active. Returns the number of deleted files.
  Future<int> sweepPartFiles() async {
    var removed = 0;
    for (final dir in [location.blobsDir, location.thumbsDir]) {
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.part')) {
          try {
            await entity.delete();
            removed++;
          } on FileSystemException {
            // Best effort.
          }
        }
      }
    }
    return removed;
  }
}
