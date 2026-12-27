import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_gallery/core/crypto/blob_cipher.dart';
import 'package:vault_gallery/core/crypto/crypto_exceptions.dart';
import 'package:vault_gallery/core/crypto/key_hierarchy.dart';
import 'package:vault_gallery/core/crypto/password_policy.dart';
import 'package:vault_gallery/core/crypto/recovery_key.dart';
import 'package:vault_gallery/core/crypto/secure_bytes.dart';
import 'package:vault_gallery/core/crypto/vault_crypto.dart';
import 'package:vault_gallery/core/crypto/vault_header.dart';

Uint8List _bytes(int length, {int seed = 1}) {
  final out = Uint8List(length);
  var x = seed;
  for (var i = 0; i < length; i++) {
    x = (x * 1103515245 + 12345) & 0x7FFFFFFF;
    out[i] = (x >> 16) & 0xFF;
  }
  return out;
}

Uint8List _sha256(List<int> data) =>
    Uint8List.fromList(crypto.sha256.convert(data).bytes);

Future<File> _tempFile(String name, Uint8List content) async {
  final dir = await Directory.systemTemp.createTemp('vault_gallery_test_');
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(content, flush: true);
  return file;
}

void main() {
  final testKdf = KdfParams.forTesting();
  final cryptoService = VaultCrypto();

  group('secure bytes', () {
    test('constantTimeEquals', () {
      expect(constantTimeEquals([1, 2, 3], [1, 2, 3]), isTrue);
      expect(constantTimeEquals([1, 2, 3], [1, 2, 4]), isFalse);
      expect(constantTimeEquals([1, 2], [1, 2, 3]), isFalse);
      expect(constantTimeEquals([], []), isTrue);
    });

    test('hex round trip', () {
      final data = _bytes(32);
      expect(hexToBytes(bytesToHex(data)), data);
      expect(hexToBytes('xyz'), isNull);
    });
  });

  group('recovery key', () {
    test('encodes, formats, and parses back', () {
      final key = RecoveryKey.generate();
      final encoded = key.encoded;
      expect(encoded.length, RecoveryKey.encodedLength + 11); // dashes
      expect(encoded, matches(RegExp(r'^[0-9A-HJKMNP-TV-Z-]+$')));
      final parsed = RecoveryKey.parse(encoded);
      expect(parsed.dataBytes, key.dataBytes);
    });

    test('accepts lowercase, spaces, and ambiguous aliases', () {
      final key = RecoveryKey.generate();
      final messy = key.encoded.toLowerCase().replaceAll('-', ' ');
      expect(RecoveryKey.parse(messy).dataBytes, key.dataBytes);
      final normalized = key.encoded.replaceAll('0', 'O').replaceAll('1', 'l');
      expect(RecoveryKey.parse(normalized).dataBytes, key.dataBytes);
    });

    test('checksum catches typos', () {
      final key = RecoveryKey.generate();
      final chars = key.encoded.split('');
      // Flip the first character to a different alphabet character.
      final firstData = chars.firstWhere((c) => c != '-');
      final index = chars.indexOf(firstData);
      chars[index] = firstData == '0' ? '2' : '0';
      expect(RecoveryKey.tryParse(chars.join()), isNull);
    });

    test('rejects bad input', () {
      expect(
        () => RecoveryKey.parse('too-short'),
        throwsA(isA<CryptoException>()),
      );
      expect(
        () => RecoveryKey.parse('!' * 70),
        throwsA(isA<CryptoException>()),
      );
    });
  });

  group('vault header', () {
    test('serializes to fixed 256 bytes and parses back', () async {
      final created = await cryptoService.createVault(
        password: 'correct horse battery staple',
        kdfParams: testKdf,
        now: DateTime.utc(2026, 1, 2, 3, 4, 5),
      );
      final bytes = created.header.toBytes();
      expect(bytes.length, VaultHeader.headerLength);
      final parsed = VaultHeader.fromBytes(bytes);
      expect(parsed.vaultId, created.header.vaultId);
      expect(parsed.createdAtMs, created.header.createdAtMs);
      expect(parsed.kdf.memoryKiB, testKdf.memoryKiB);
      expect(parsed.kdf.salt, testKdf.salt);
      expect(parsed.passwordSlot, created.header.passwordSlot);
      expect(parsed.recoverySlot, created.header.recoverySlot);
    });

    test('rejects bad magic, version, length, and KDF params', () async {
      final created = await cryptoService.createVault(
        password: 'correct horse battery staple',
        kdfParams: testKdf,
      );
      final bytes = created.header.toBytes();
      final badMagic = Uint8List.fromList(bytes)..[0] = 0;
      expect(
        () => VaultHeader.fromBytes(badMagic),
        throwsA(isA<VaultFormatException>()),
      );
      final badVersion = Uint8List.fromList(bytes)..[5] = 9;
      expect(
        () => VaultHeader.fromBytes(badVersion),
        throwsA(isA<VaultFormatException>()),
      );
      expect(
        () => VaultHeader.fromBytes(Uint8List(10)),
        throwsA(isA<VaultFormatException>()),
      );
      final badKdf = Uint8List.fromList(bytes);
      Bin.writeUint32(ByteData.view(badKdf.buffer), 36, 1);
      expect(
        () => VaultHeader.fromBytes(badKdf),
        throwsA(isA<VaultFormatException>()),
      );
    });

    test(
      'two vaults have identical-size headers with identical layout',
      () async {
        final a = await cryptoService.createVault(
          password: 'correct horse battery staple',
          kdfParams: testKdf,
        );
        final b = await cryptoService.createVault(
          password: 'another very long passphrase',
          kdfParams: testKdf,
        );
        expect(a.header.toBytes().length, b.header.toBytes().length);
        expect(a.header.vaultId, isNot(b.header.vaultId));
        expect(a.header.recoverySlot.length, b.header.recoverySlot.length);
      },
    );
  });

  group('key hierarchy', () {
    test('HKDF subkeys are deterministic and domain-separated', () async {
      final master = _bytes(32);
      final vaultId = _bytes(16);
      final a = await KeyDerivation.deriveSubkeys(
        masterKey: master,
        vaultId: vaultId,
      );
      final b = await KeyDerivation.deriveSubkeys(
        masterKey: master,
        vaultId: vaultId,
      );
      final wrapA = await a.wrapKey.extractBytes();
      final wrapB = await b.wrapKey.extractBytes();
      final dbA = await a.dbKey.extractBytes();
      expect(wrapA, wrapB);
      expect(wrapA, isNot(dbA));
      expect(wrapA, isNot(master));
    });

    test('wrapping rejects wrong key and wrong AAD', () async {
      final key = _bytes(32, seed: 7);
      final wrapping = _bytes(32, seed: 9);
      final wrapped = await KeyWrapper.wrap(
        keyBytes: key,
        wrappingKey: SecretKey(wrapping),
        aad: [1, 2, 3],
      );
      expect(wrapped.length, KeyWrapper.wrappedKeyLength);
      final unwrapped = await KeyWrapper.unwrap(
        wrapped: wrapped,
        wrappingKey: SecretKey(wrapping),
        aad: [1, 2, 3],
      );
      expect(unwrapped, key);

      await expectLater(
        KeyWrapper.unwrap(
          wrapped: wrapped,
          wrappingKey: SecretKey(wrapping),
          aad: [1, 2, 4],
        ),
        throwsA(isA<AuthenticationException>()),
      );
      await expectLater(
        KeyWrapper.unwrap(
          wrapped: wrapped,
          wrappingKey: SecretKey(_bytes(32, seed: 10)),
          aad: [1, 2, 3],
        ),
        throwsA(isA<AuthenticationException>()),
      );
    });
  });

  group('vault crypto', () {
    const password = 'copper river window lantern';

    test('create + unlock with password', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      final unlocked = await cryptoService.unlockWithPassword(
        header: created.header,
        password: password,
      );
      expect(unlocked.masterKey, created.masterKey);
      final slot = created.header.passwordSlot;
      expect(bytesToHex(slot), isNot(bytesToHex(created.masterKey)));
    });

    test('wrong password fails', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      await expectLater(
        cryptoService.unlockWithPassword(
          header: created.header,
          password: 'wrong password entirely',
        ),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('recovery key unlocks the same master key', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      final parsedKey = RecoveryKey.parse(created.recoveryKey.encoded);
      final unlocked = await cryptoService.unlockWithRecovery(
        header: created.header,
        recoveryKey: parsedKey,
      );
      expect(unlocked.masterKey, created.masterKey);
    });

    test('tampering with KDF parameters breaks password unlock', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      final bytes = created.header.toBytes();
      // Change iterations (offset 40) to a different plausible value.
      Bin.writeUint32(ByteData.view(bytes.buffer), 40, testKdf.iterations + 1);
      final tampered = VaultHeader.fromBytes(bytes);
      await expectLater(
        cryptoService.unlockWithPassword(header: tampered, password: password),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('tampering with a slot byte breaks unlock', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      final bytes = created.header.toBytes();
      bytes[70] ^= 0x01; // inside password slot
      final tampered = VaultHeader.fromBytes(bytes);
      await expectLater(
        cryptoService.unlockWithPassword(header: tampered, password: password),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('recovery slot is independent of password KDF metadata', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      final unlocked = await cryptoService.unlockWithPassword(
        header: created.header,
        password: password,
      );
      final newHeader = await cryptoService.changePassword(
        current: unlocked,
        newPassword: 'new passphrase with enough entropy',
        newKdfParams: KdfParams.forTesting(),
      );
      // Old password no longer works.
      await expectLater(
        cryptoService.unlockWithPassword(header: newHeader, password: password),
        throwsA(isA<AuthenticationException>()),
      );
      // New password works and yields the same master key.
      final relocked = await cryptoService.unlockWithPassword(
        header: newHeader,
        password: 'new passphrase with enough entropy',
      );
      expect(relocked.masterKey, created.masterKey);
      // Recovery key still works after password change.
      final recovered = await cryptoService.unlockWithRecovery(
        header: newHeader,
        recoveryKey: created.recoveryKey,
      );
      expect(recovered.masterKey, created.masterKey);
    });

    test('regenerated recovery key replaces the old one', () async {
      final created = await cryptoService.createVault(
        password: password,
        kdfParams: testKdf,
      );
      final unlocked = await cryptoService.unlockWithPassword(
        header: created.header,
        password: password,
      );
      final result = await cryptoService.regenerateRecoveryKey(
        current: unlocked,
      );
      expect(
        result.recoveryKey.dataBytes,
        isNot(created.recoveryKey.dataBytes),
      );
      await expectLater(
        cryptoService.unlockWithRecovery(
          header: result.header,
          recoveryKey: created.recoveryKey,
        ),
        throwsA(isA<AuthenticationException>()),
      );
      final reopened = await cryptoService.unlockWithRecovery(
        header: result.header,
        recoveryKey: result.recoveryKey,
      );
      expect(reopened.masterKey, created.masterKey);
      // Password unlock is unaffected.
      final viaPassword = await cryptoService.unlockWithPassword(
        header: result.header,
        password: password,
      );
      expect(viaPassword.masterKey, created.masterKey);
    });
  });

  group('blob cipher (bytes)', () {
    final key = _bytes(32, seed: 21);
    final blobId = _bytes(16, seed: 22);

    Future<EncryptedBlob> enc(
      Uint8List plain, {
      BlobDomain domain = BlobDomain.original,
    }) {
      return BlobCipher.encryptBytes(
        plaintext: plain,
        keyBytes: key,
        blobId: blobId,
        domain: domain,
      );
    }

    test('round trip for empty, small, exact chunk, and multi-chunk', () async {
      for (final length in [
        0,
        1,
        1000,
        BlobCipher.chunkSize,
        BlobCipher.chunkSize + 1,
        200000,
      ]) {
        final plain = _bytes(length, seed: length + 3);
        final encrypted = await enc(plain);
        expect(encrypted.sha256, _sha256(plain));
        expect(encrypted.plaintextLength, length);
        expect(
          encrypted.chunkCount,
          length == 0
              ? 1
              : (length + BlobCipher.chunkSize - 1) ~/ BlobCipher.chunkSize,
        );
        final decrypted = await BlobCipher.decryptBytes(
          data: encrypted.data,
          keyBytes: key,
          blobId: blobId,
          expectedSha256: encrypted.sha256,
        );
        expect(decrypted.data, plain);
        expect(decrypted.sha256, encrypted.sha256);
      }
    });

    test('wrong key, blob id, or domain fails', () async {
      final plain = _bytes(70000, seed: 1);
      final encrypted = await enc(plain);
      await expectLater(
        BlobCipher.decryptBytes(
          data: encrypted.data,
          keyBytes: _bytes(32, seed: 99),
          blobId: blobId,
        ),
        throwsA(isA<AuthenticationException>()),
      );
      await expectLater(
        BlobCipher.decryptBytes(
          data: encrypted.data,
          keyBytes: key,
          blobId: _bytes(16, seed: 5),
        ),
        throwsA(isA<AuthenticationException>()),
      );
      await expectLater(
        BlobCipher.decryptBytes(
          data: encrypted.data,
          keyBytes: key,
          blobId: blobId,
          domain: BlobDomain.thumb,
        ),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('tampered ciphertext or tag fails', () async {
      final plain = _bytes(100000, seed: 4);
      final encrypted = await enc(plain);
      final tampered = Uint8List.fromList(encrypted.data);
      tampered[tampered.length - 40] ^= 0x01;
      await expectLater(
        BlobCipher.decryptBytes(data: tampered, keyBytes: key, blobId: blobId),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('swapped chunks fail', () async {
      final plain = _bytes(BlobCipher.chunkSize * 2, seed: 8);
      final encrypted = await enc(plain);
      final frameLength =
          BlobCipher.nonceLength + BlobCipher.macLength + BlobCipher.chunkSize;
      final data = Uint8List.fromList(encrypted.data);
      final frame0 = Uint8List.fromList(
        data.sublist(
          BlobCipher.headerLength,
          BlobCipher.headerLength + frameLength,
        ),
      );
      final frame1Start = BlobCipher.headerLength + frameLength;
      final frame1 = Uint8List.fromList(
        data.sublist(frame1Start, frame1Start + frameLength),
      );
      data.setRange(
        BlobCipher.headerLength,
        BlobCipher.headerLength + frameLength,
        frame1,
      );
      data.setRange(frame1Start, frame1Start + frameLength, frame0);
      await expectLater(
        BlobCipher.decryptBytes(data: data, keyBytes: key, blobId: blobId),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('truncated data fails', () async {
      final encrypted = await enc(_bytes(1000, seed: 5));
      await expectLater(
        BlobCipher.decryptBytes(
          data: encrypted.data.sublist(0, encrypted.data.length - 1),
          keyBytes: key,
          blobId: blobId,
        ),
        throwsA(isA<CryptoException>()),
      );
      await expectLater(
        BlobCipher.decryptBytes(
          data: encrypted.data.sublist(0, 5),
          keyBytes: key,
          blobId: blobId,
        ),
        throwsA(isA<VaultFormatException>()),
      );
    });

    test('trailing data fails', () async {
      final encrypted = await enc(_bytes(1000, seed: 6));
      final withTrailing = Uint8List(encrypted.data.length + 1)
        ..setRange(0, encrypted.data.length, encrypted.data);
      await expectLater(
        BlobCipher.decryptBytes(
          data: withTrailing,
          keyBytes: key,
          blobId: blobId,
        ),
        throwsA(isA<VaultFormatException>()),
      );
    });

    test('tampering with plaintext length header fails', () async {
      final encrypted = await enc(_bytes(1000, seed: 7));
      final tampered = Uint8List.fromList(encrypted.data);
      Bin.writeUint64(ByteData.view(tampered.buffer), 8, 999);
      await expectLater(
        BlobCipher.decryptBytes(data: tampered, keyBytes: key, blobId: blobId),
        throwsA(isA<CryptoException>()),
      );
    });

    test('rejects bad framing inputs', () async {
      await expectLater(
        BlobCipher.encryptBytes(
          plaintext: Uint8List(1),
          keyBytes: Uint8List(5),
          blobId: blobId,
        ),
        throwsA(isA<VaultFormatException>()),
      );
      await expectLater(
        BlobCipher.encryptBytes(
          plaintext: Uint8List(1),
          keyBytes: key,
          blobId: Uint8List(2),
        ),
        throwsA(isA<VaultFormatException>()),
      );
    });
  });

  group('blob cipher (files)', () {
    final key = _bytes(32, seed: 31);
    final blobId = _bytes(16, seed: 32);

    test('encryptFile + decryptFile round trip and verify-only', () async {
      final plain = _bytes(BlobCipher.chunkSize * 2 + 123, seed: 11);
      final src = await _tempFile('src.bin', plain);
      final encFile = File(
        '${src.parent.path}${Platform.pathSeparator}blob.enc',
      );
      final outFile = File(
        '${src.parent.path}${Platform.pathSeparator}out.bin',
      );
      final encResult = await BlobCipher.encryptFile(
        source: src,
        destination: encFile,
        keyBytes: key,
        blobId: blobId,
      );
      expect(encResult.sha256, _sha256(plain));
      expect(encResult.plaintextLength, plain.length);
      expect(encResult.chunkCount, 3);
      expect(await encFile.length(), greaterThan(plain.length));

      final decResult = await BlobCipher.decryptFile(
        source: encFile,
        destination: outFile,
        keyBytes: key,
        blobId: blobId,
        expectedSha256: encResult.sha256,
      );
      expect(decResult.sha256, encResult.sha256);
      expect(await outFile.readAsBytes(), plain);

      // Verify-only (no destination).
      final verify = await BlobCipher.decryptFile(
        source: encFile,
        keyBytes: key,
        blobId: blobId,
        expectedSha256: encResult.sha256,
      );
      expect(verify.sha256, encResult.sha256);

      // Wrong expected hash fails.
      await expectLater(
        BlobCipher.decryptFile(
          source: encFile,
          keyBytes: key,
          blobId: blobId,
          expectedSha256: _bytes(32, seed: 0),
        ),
        throwsA(isA<AuthenticationException>()),
      );
      await src.parent.delete(recursive: true);
    });

    test('empty file round trip', () async {
      final src = await _tempFile('empty.bin', Uint8List(0));
      final encFile = File(
        '${src.parent.path}${Platform.pathSeparator}empty.enc',
      );
      final outFile = File(
        '${src.parent.path}${Platform.pathSeparator}empty.out',
      );
      final encResult = await BlobCipher.encryptFile(
        source: src,
        destination: encFile,
        keyBytes: key,
        blobId: blobId,
      );
      expect(encResult.chunkCount, 1);
      expect(encResult.sha256, _sha256([]));
      expect(
        await encFile.length(),
        BlobCipher.headerLength + BlobCipher.nonceLength + BlobCipher.macLength,
      );
      await BlobCipher.decryptFile(
        source: encFile,
        destination: outFile,
        keyBytes: key,
        blobId: blobId,
      );
      expect(await outFile.length(), 0);
      await src.parent.delete(recursive: true);
    });

    test(
      'parallel decrypt matches sequential, rejects tampering/truncation',
      () async {
        final key = _bytes(32, seed: 71);
        final blobId = _bytes(16, seed: 72);
        final dir = await Directory.systemTemp.createTemp('vg_parallel_test_');
        addTearDown(() => dir.delete(recursive: true));
        for (final length in [300000, BlobCipher.chunkSize * 2 + 17]) {
          final plain = _bytes(length, seed: length);
          final src = File(
            '${dir.path}${Platform.pathSeparator}src_$length.bin',
          );
          final enc = File(
            '${dir.path}${Platform.pathSeparator}enc_$length.bin',
          );
          final out = File(
            '${dir.path}${Platform.pathSeparator}out_$length.bin',
          );
          await src.writeAsBytes(plain, flush: true);
          await BlobCipher.encryptFile(
            source: src,
            destination: enc,
            keyBytes: key,
            blobId: blobId,
          );
          final resultLen = await BlobCipher.decryptFileParallel(
            source: enc,
            destination: out,
            keyBytes: key,
            blobId: blobId,
            workers: 3,
          );
          expect(resultLen, length);
          expect(await out.readAsBytes(), plain);

          // Tampered ciphertext fails authentication.
          final tampered = File(
            '${dir.path}${Platform.pathSeparator}t_$length.bin',
          );
          final data = await enc.readAsBytes();
          data[data.length - 5] ^= 0x01;
          await tampered.writeAsBytes(data, flush: true);
          await expectLater(
            BlobCipher.decryptFileParallel(
              source: tampered,
              destination: File(
                '${dir.path}${Platform.pathSeparator}t_out_$length.bin',
              ),
              keyBytes: key,
              blobId: blobId,
              workers: 3,
            ),
            throwsA(isA<AuthenticationException>()),
          );

          // Truncated source fails.
          final truncated = File(
            '${dir.path}${Platform.pathSeparator}tr_$length.bin',
          );
          await truncated.writeAsBytes(
            data.sublist(0, data.length ~/ 2),
            flush: true,
          );
          await expectLater(
            BlobCipher.decryptFileParallel(
              source: truncated,
              destination: File(
                '${dir.path}${Platform.pathSeparator}tr_out_$length.bin',
              ),
              keyBytes: key,
              blobId: blobId,
              workers: 3,
            ),
            throwsA(isA<CryptoException>()),
          );
        }
      },
    );

    test('empty file parallel falls back to sequential and succeeds', () async {
      final key = _bytes(32, seed: 73);
      final blobId = _bytes(16, seed: 74);
      final dir = await Directory.systemTemp.createTemp('vg_parallel_empty_');
      addTearDown(() => dir.delete(recursive: true));
      final src = File('${dir.path}${Platform.pathSeparator}s.bin')
        ..writeAsBytesSync([]);
      final enc = File('${dir.path}${Platform.pathSeparator}e.bin');
      final out = File('${dir.path}${Platform.pathSeparator}o.bin');
      await BlobCipher.encryptFile(
        source: src,
        destination: enc,
        keyBytes: key,
        blobId: blobId,
      );
      expect(
        await BlobCipher.decryptFileParallel(
          source: enc,
          destination: out,
          keyBytes: key,
          blobId: blobId,
          workers: 4,
        ),
        0,
      );
      expect(await out.length(), 0);
    });

    test('file tamper and truncation fail', () async {
      final src = await _tempFile('src2.bin', _bytes(90000, seed: 2));
      final encFile = File('${src.parent.path}${Platform.pathSeparator}b.enc');
      await BlobCipher.encryptFile(
        source: src,
        destination: encFile,
        keyBytes: key,
        blobId: blobId,
      );
      final data = await encFile.readAsBytes();

      final tampered = File('${src.parent.path}${Platform.pathSeparator}t.enc');
      final t = Uint8List.fromList(data);
      t[t.length - 5] ^= 0x01;
      await tampered.writeAsBytes(t, flush: true);
      await expectLater(
        BlobCipher.decryptFile(source: tampered, keyBytes: key, blobId: blobId),
        throwsA(isA<AuthenticationException>()),
      );

      final truncated = File(
        '${src.parent.path}${Platform.pathSeparator}tr.enc',
      );
      await truncated.writeAsBytes(
        data.sublist(0, data.length - 1),
        flush: true,
      );
      await expectLater(
        BlobCipher.decryptFile(
          source: truncated,
          keyBytes: key,
          blobId: blobId,
        ),
        throwsA(isA<CryptoException>()),
      );
      await src.parent.delete(recursive: true);
    });
  });

  group('password policy', () {
    test('enforces minimum length and gives useful strength ordering', () {
      expect(PasswordPolicy.validate('short'), isNotNull);
      expect(PasswordPolicy.validate('elevenchars'), isNotNull); // 11
      expect(PasswordPolicy.validate('twelve chars'), isNull);
      expect(PasswordPolicy.validate('            '), isNotNull);
      final weak = PasswordPolicy.strength('aaaaaaaaaaaa');
      final fair = PasswordPolicy.strength('correcthorse');
      final strong = PasswordPolicy.strength('copper river window lantern 47');
      expect(weak, lessThan(fair));
      expect(fair, lessThan(strong));
      expect(strong, inInclusiveRange(0.0, 1.0));
    });
  });
}
