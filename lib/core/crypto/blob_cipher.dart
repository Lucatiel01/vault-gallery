import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'crypto_exceptions.dart';
import 'secure_bytes.dart';

/// Which kind of content is stored in a blob. Mixed into every chunk's AAD so
/// a thumbnail blob cannot be substituted for an original of the same item.
enum BlobDomain {
  original(0),
  thumb(1);

  const BlobDomain(this.id);
  final int id;
}

class BlobFileResult {
  final Uint8List sha256;
  final int plaintextLength;
  final int chunkCount;

  const BlobFileResult({
    required this.sha256,
    required this.plaintextLength,
    required this.chunkCount,
  });
}

class EncryptedBlob {
  final Uint8List data;
  final Uint8List sha256;
  final int plaintextLength;
  final int chunkCount;

  const EncryptedBlob({
    required this.data,
    required this.sha256,
    required this.plaintextLength,
    required this.chunkCount,
  });
}

class DecryptedBlob {
  final Uint8List data;
  final Uint8List sha256;

  const DecryptedBlob({required this.data, required this.sha256});
}

/// Chunked AES-256-GCM file encryption.
///
/// Format:
///   header (16 bytes): magic "VGB1" | version(1) | reserved(3) |
///                      total plaintext length (uint64, big endian)
///   then ceil(len / 64 KiB) frames (at least one frame for empty input):
///     nonce(12) | mac(16) | ciphertext(chunkLength)
///
/// Every chunk uses a random 96-bit nonce and an AAD binding:
///   domain, format version, blob id, total length, chunk index, final flag.
class BlobCipher {
  static const int chunkSize = 65536;
  static const int headerLength = 16;
  static const int nonceLength = 12;
  static const int macLength = 16;
  static const List<int> magicBytes = [0x56, 0x47, 0x42, 0x31]; // 'VGB1'
  static const int formatVersion = 1;
  static const int blobIdLength = 16;
  static const int maxPlaintextLength = 1 << 44; // 16 TiB sanity cap

  static final AesGcm _aes = AesGcm.with256bits();

  // ---------------------------------------------------------------------------
  // Bytes (notes, thumbnails, tests)
  // ---------------------------------------------------------------------------

  static Future<EncryptedBlob> encryptBytes({
    required Uint8List plaintext,
    required Uint8List keyBytes,
    required Uint8List blobId,
    BlobDomain domain = BlobDomain.original,
  }) async {
    _validateInputs(keyBytes, blobId);
    if (plaintext.length > maxPlaintextLength) {
      throw const VaultFormatException('Plaintext too large');
    }
    final key = SecretKey(keyBytes);
    final totalLength = plaintext.length;
    final chunkCount = chunkCountFor(totalLength);
    final out = BytesBuilder(copy: false);
    out.add(_encodeHeader(totalLength));
    final hashSink = _DigestCapture();
    final hash = crypto.sha256.startChunkedConversion(hashSink);

    for (var index = 0; index < chunkCount; index++) {
      final start = index * chunkSize;
      final end = math.min(start + chunkSize, totalLength);
      final chunk = Uint8List.sublistView(plaintext, start, end);
      final frame = await _encryptChunk(
        aes: _aes,
        key: key,
        chunk: chunk,
        aad: _chunkAad(
          domain: domain,
          blobId: blobId,
          totalLength: totalLength,
          chunkIndex: index,
          isFinal: index == chunkCount - 1,
        ),
      );
      // NOTE: `out` uses copy: false, so `frame` must not be mutated after
      // being added here.
      out.add(frame);
      hash.add(chunk);
    }
    hash.close();
    return EncryptedBlob(
      data: out.toBytes(),
      sha256: Uint8List.fromList(hashSink.value!.bytes),
      plaintextLength: totalLength,
      chunkCount: chunkCount,
    );
  }

  static Future<DecryptedBlob> decryptBytes({
    required Uint8List data,
    required Uint8List keyBytes,
    required Uint8List blobId,
    BlobDomain domain = BlobDomain.original,
    Uint8List? expectedSha256,
  }) async {
    _validateInputs(keyBytes, blobId);
    final key = SecretKey(keyBytes);
    final totalLength = _parseHeader(data);
    final chunkCount = chunkCountFor(totalLength);
    final out = BytesBuilder(copy: false);
    final hashSink = _DigestCapture();
    final hash = crypto.sha256.startChunkedConversion(hashSink);
    var offset = headerLength;

    for (var index = 0; index < chunkCount; index++) {
      final chunkLength = _chunkLengthFor(totalLength, index);
      final frameLength = nonceLength + macLength + chunkLength;
      if (offset + frameLength > data.length) {
        throw const VaultFormatException('Encrypted blob is truncated');
      }
      final plain = await _decryptFrame(
        aes: _aes,
        key: key,
        frame: Uint8List.sublistView(data, offset, offset + frameLength),
        aad: _chunkAad(
          domain: domain,
          blobId: blobId,
          totalLength: totalLength,
          chunkIndex: index,
          isFinal: index == chunkCount - 1,
        ),
      );
      if (plain.length != chunkLength) {
        throw const VaultFormatException('Encrypted blob is malformed');
      }
      out.add(plain);
      hash.add(plain);
      offset += frameLength;
    }
    if (offset != data.length) {
      throw const VaultFormatException('Encrypted blob has trailing data');
    }
    hash.close();
    final digest = Uint8List.fromList(hashSink.value!.bytes);
    if (expectedSha256 != null && !constantTimeEquals(digest, expectedSha256)) {
      throw const AuthenticationException('Content hash mismatch');
    }
    return DecryptedBlob(data: out.toBytes(), sha256: digest);
  }

  // ---------------------------------------------------------------------------
  // Files (photos, videos, large note bodies)
  // ---------------------------------------------------------------------------

  /// Streams [source] into an encrypted blob at [destination]. The destination
  /// is overwritten and flushed. Callers should write to a `.part` path and
  /// rename atomically after this returns.
  static Future<BlobFileResult> encryptFile({
    required File source,
    required File destination,
    required Uint8List keyBytes,
    required Uint8List blobId,
    BlobDomain domain = BlobDomain.original,
  }) async {
    _validateInputs(keyBytes, blobId);
    final key = SecretKey(keyBytes);
    final totalLength = await source.length();
    if (totalLength > maxPlaintextLength) {
      throw const VaultFormatException('Plaintext too large');
    }
    final chunkCount = chunkCountFor(totalLength);
    final input = await source.open(mode: FileMode.read);
    RandomAccessFile? output;
    try {
      output = await destination.open(mode: FileMode.write);
      await output.writeFrom(_encodeHeader(totalLength));
      final hashSink = _DigestCapture();
      final hash = crypto.sha256.startChunkedConversion(hashSink);
      var offset = 0;

      for (var index = 0; index < chunkCount; index++) {
        final chunkLength = _chunkLengthFor(totalLength, index);
        final chunk = await _readExact(input, chunkLength);
        if (chunk.length != chunkLength) {
          throw const VaultFormatException(
            'Source file size changed during encryption',
          );
        }
        final frame = await _encryptChunk(
          aes: _aes,
          key: key,
          chunk: chunk,
          aad: _chunkAad(
            domain: domain,
            blobId: blobId,
            totalLength: totalLength,
            chunkIndex: index,
            isFinal: index == chunkCount - 1,
          ),
        );
        await output.writeFrom(frame);
        hash.add(chunk);
        offset += chunk.length;
        wipeBytes(chunk);
        wipeBytes(frame);
      }
      hash.close();
      if (offset != totalLength || (await input.read(1)).isNotEmpty) {
        throw const VaultFormatException(
          'Source file size changed during encryption',
        );
      }
      await output.flush();
      return BlobFileResult(
        sha256: Uint8List.fromList(hashSink.value!.bytes),
        plaintextLength: totalLength,
        chunkCount: chunkCount,
      );
    } finally {
      await input.close();
      await output?.close();
    }
  }

  /// Decrypts [source]. When [destination] is null the file is verified and
  /// discarded. Returns the plaintext SHA-256. Throws on tampering/truncation.
  static Future<BlobFileResult> decryptFile({
    required File source,
    File? destination,
    required Uint8List keyBytes,
    required Uint8List blobId,
    BlobDomain domain = BlobDomain.original,
    Uint8List? expectedSha256,
  }) async {
    _validateInputs(keyBytes, blobId);
    final key = SecretKey(keyBytes);
    final input = await source.open(mode: FileMode.read);
    RandomAccessFile? output;
    try {
      final headerBytes = await _readExact(input, headerLength);
      if (headerBytes.length != headerLength) {
        throw const VaultFormatException('Encrypted blob is truncated');
      }
      final totalLength = _parseHeader(headerBytes);
      final chunkCount = chunkCountFor(totalLength);
      if (destination != null) {
        output = await destination.open(mode: FileMode.write);
      }
      final hashSink = _DigestCapture();
      final hash = crypto.sha256.startChunkedConversion(hashSink);

      for (var index = 0; index < chunkCount; index++) {
        final chunkLength = _chunkLengthFor(totalLength, index);
        final frameLength = nonceLength + macLength + chunkLength;
        final frame = await _readExact(input, frameLength);
        if (frame.length != frameLength) {
          throw const VaultFormatException('Encrypted blob is truncated');
        }
        final plain = await _decryptFrame(
          aes: _aes,
          key: key,
          frame: frame,
          aad: _chunkAad(
            domain: domain,
            blobId: blobId,
            totalLength: totalLength,
            chunkIndex: index,
            isFinal: index == chunkCount - 1,
          ),
        );
        if (plain.length != chunkLength) {
          throw const VaultFormatException('Encrypted blob is malformed');
        }
        await output?.writeFrom(plain);
        hash.add(plain);
        wipeBytes(plain);
        wipeBytes(frame);
      }
      if ((await input.read(1)).isNotEmpty) {
        throw const VaultFormatException('Encrypted blob has trailing data');
      }
      hash.close();
      await output?.flush();
      final digest = Uint8List.fromList(hashSink.value!.bytes);
      if (expectedSha256 != null &&
          !constantTimeEquals(digest, expectedSha256)) {
        throw const AuthenticationException('Content hash mismatch');
      }
      return BlobFileResult(
        sha256: digest,
        plaintextLength: totalLength,
        chunkCount: chunkCount,
      );
    } finally {
      await input.close();
      await output?.close();
    }
  }

  /// Decrypts [source] to [destination] using parallel isolates (one per chunk
  /// range) for fast video temp-file playback. Every chunk is still
  /// authenticated with AES-256-GCM and the same AAD; the plaintext SHA-256 is
  /// not recomputed (GCM authentication covers integrity).
  static Future<int> decryptFileParallel({
    required File source,
    required File destination,
    required Uint8List keyBytes,
    required Uint8List blobId,
    BlobDomain domain = BlobDomain.original,
    int workers = 4,
  }) async {
    _validateInputs(keyBytes, blobId);
    final headerHandle = await source.open(mode: FileMode.read);
    final int totalLength;
    try {
      final header = await _readExact(headerHandle, headerLength);
      if (header.length != headerLength) {
        throw const VaultFormatException('Encrypted blob is truncated');
      }
      totalLength = _parseHeader(header);
    } finally {
      await headerHandle.close();
    }
    final chunkCount = chunkCountFor(totalLength);
    if (workers <= 1 || chunkCount < 2) {
      await decryptFile(
        source: source,
        destination: destination,
        keyBytes: keyBytes,
        blobId: blobId,
        domain: domain,
      );
      return totalLength;
    }

    // Pre-size the destination so workers can write to disjoint offsets.
    final pre = await destination.open(mode: FileMode.write);
    try {
      await pre.truncate(totalLength);
    } finally {
      await pre.close();
    }

    final workerCount = math.min(workers, chunkCount);
    final ranges = <({int start, int end})>[];
    final base = chunkCount ~/ workerCount;
    final remainder = chunkCount % workerCount;
    var next = 0;
    for (var w = 0; w < workerCount; w++) {
      final len = base + (w < remainder ? 1 : 0);
      if (len <= 0) continue;
      ranges.add((start: next, end: next + len));
      next += len;
    }

    final sourcePath = source.path;
    final destPath = destination.path;
    await Future.wait([
      for (final range in ranges)
        Isolate.run(
          () => _decryptRangeWorker(
            _DecryptRangeArgs(
              sourcePath: sourcePath,
              destPath: destPath,
              keyBytes: keyBytes,
              blobId: blobId,
              domainId: domain.id,
              totalLength: totalLength,
              startChunk: range.start,
              endChunk: range.end,
            ),
          ),
        ),
    ]);
    return totalLength;
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  static int chunkCountFor(int plaintextLength) =>
      plaintextLength == 0 ? 1 : (plaintextLength + chunkSize - 1) ~/ chunkSize;

  static int _chunkLengthFor(int totalLength, int index) {
    if (totalLength == 0) return 0;
    final start = index * chunkSize;
    return math.min(chunkSize, totalLength - start);
  }

  static void _validateInputs(Uint8List keyBytes, Uint8List blobId) {
    if (keyBytes.length != 32) {
      throw const VaultFormatException('Blob key must be 32 bytes');
    }
    if (blobId.length != blobIdLength) {
      throw const VaultFormatException('Blob id must be 16 bytes');
    }
  }

  static Uint8List _encodeHeader(int totalLength) {
    final header = Uint8List(headerLength);
    header.setRange(0, 4, magicBytes);
    header[4] = formatVersion;
    Bin.writeUint64(ByteData.view(header.buffer), 8, totalLength);
    return header;
  }

  static int _parseHeader(Uint8List bytes) {
    if (bytes.length < headerLength) {
      throw const VaultFormatException('Encrypted blob is truncated');
    }
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != magicBytes[i]) {
        throw const VaultFormatException('Encrypted blob magic mismatch');
      }
    }
    if (bytes[4] != formatVersion) {
      throw VaultFormatException('Unsupported blob version: ${bytes[4]}');
    }
    final totalLength = Bin.readUint64(bytes, 8);
    if (totalLength > maxPlaintextLength) {
      throw const VaultFormatException('Encrypted blob length is invalid');
    }
    return totalLength;
  }

  static Uint8List _chunkAad({
    required BlobDomain domain,
    required Uint8List blobId,
    required int totalLength,
    required int chunkIndex,
    required bool isFinal,
  }) {
    final b = BytesBuilder(copy: false);
    b.add(utf8.encode('vault-gallery/blob-v1'));
    b.addByte(domain.id);
    b.addByte(formatVersion);
    b.add(blobId);
    final tail = Uint8List(8 + 4 + 1);
    Bin.writeUint64(ByteData.view(tail.buffer), 0, totalLength);
    Bin.writeUint32(ByteData.view(tail.buffer), 8, chunkIndex);
    tail[12] = isFinal ? 1 : 0;
    b.add(tail);
    return b.toBytes();
  }

  static Future<Uint8List> _encryptChunk({
    required AesGcm aes,
    required SecretKey key,
    required Uint8List chunk,
    required List<int> aad,
  }) async {
    final nonce = randomBytes(nonceLength);
    final box = await aes.encrypt(
      chunk,
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );
    final frame = Uint8List(nonceLength + macLength + box.cipherText.length);
    frame.setRange(0, nonceLength, nonce);
    frame.setRange(nonceLength, nonceLength + macLength, box.mac.bytes);
    frame.setRange(nonceLength + macLength, frame.length, box.cipherText);
    return frame;
  }

  static Future<Uint8List> _decryptFrame({
    required AesGcm aes,
    required SecretKey key,
    required Uint8List frame,
    required List<int> aad,
  }) async {
    if (frame.length < nonceLength + macLength) {
      throw const VaultFormatException('Encrypted chunk is truncated');
    }
    final nonce = frame.sublist(0, nonceLength);
    final mac = Mac(frame.sublist(nonceLength, nonceLength + macLength));
    final cipherText = frame.sublist(nonceLength + macLength);
    try {
      final clear = await aes.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: mac),
        secretKey: key,
        aad: aad,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const AuthenticationException('Chunk authentication failed');
    }
  }

  static Future<Uint8List> _readExact(RandomAccessFile file, int length) async {
    if (length == 0) return Uint8List(0);
    final builder = BytesBuilder(copy: false);
    while (builder.length < length) {
      final part = await file.read(length - builder.length);
      if (part.isEmpty) break;
      builder.add(part);
    }
    return builder.toBytes();
  }
}

class _DecryptRangeArgs {
  final String sourcePath;
  final String destPath;
  final Uint8List keyBytes;
  final Uint8List blobId;
  final int domainId;
  final int totalLength;
  final int startChunk;
  final int endChunk;

  const _DecryptRangeArgs({
    required this.sourcePath,
    required this.destPath,
    required this.keyBytes,
    required this.blobId,
    required this.domainId,
    required this.totalLength,
    required this.startChunk,
    required this.endChunk,
  });
}

Future<void> _decryptRangeWorker(_DecryptRangeArgs args) async {
  final aes = AesGcm.with256bits();
  final key = SecretKey(args.keyBytes);
  final domain = BlobDomain.values.firstWhere((d) => d.id == args.domainId);
  final chunkCount = BlobCipher.chunkCountFor(args.totalLength);
  const frameFull =
      BlobCipher.nonceLength + BlobCipher.macLength + BlobCipher.chunkSize;
  final source = await File(args.sourcePath).open(mode: FileMode.read);
  RandomAccessFile? output;
  try {
    output = await File(args.destPath).open(mode: FileMode.append);
    // All chunks before the final one are full-size, so the frame offset of
    // any chunk is simply header + index * fullFrameLength.
    await source.setPosition(
      BlobCipher.headerLength + args.startChunk * frameFull,
    );
    await output.setPosition(args.startChunk * BlobCipher.chunkSize);
    for (var index = args.startChunk; index < args.endChunk; index++) {
      final chunkLength = BlobCipher._chunkLengthFor(args.totalLength, index);
      final frameLength =
          BlobCipher.nonceLength + BlobCipher.macLength + chunkLength;
      final frame = await BlobCipher._readExact(source, frameLength);
      if (frame.length != frameLength) {
        throw const VaultFormatException('Encrypted blob is truncated');
      }
      final plain = await BlobCipher._decryptFrame(
        aes: aes,
        key: key,
        frame: frame,
        aad: BlobCipher._chunkAad(
          domain: domain,
          blobId: args.blobId,
          totalLength: args.totalLength,
          chunkIndex: index,
          isFinal: index == chunkCount - 1,
        ),
      );
      if (plain.length != chunkLength) {
        throw const VaultFormatException('Encrypted blob is malformed');
      }
      await output.writeFrom(plain);
      wipeBytes(plain);
      wipeBytes(frame);
    }
    await output.flush();
  } finally {
    await source.close();
    await output?.close();
  }
}

class _DigestCapture implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}
