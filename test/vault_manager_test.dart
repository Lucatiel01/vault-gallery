import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/core/crypto/crypto_exceptions.dart';
import 'package:vault_gallery/core/crypto/password_kdf.dart';
import 'package:vault_gallery/core/crypto/recovery_key.dart';
import 'package:vault_gallery/core/crypto/secure_bytes.dart';
import 'package:vault_gallery/core/crypto/vault_crypto.dart';
import 'package:vault_gallery/core/crypto/vault_header.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/attempt_tracker.dart';
import 'package:vault_gallery/domain/vault_manager.dart';

class _FakeClock {
  DateTime now;
  _FakeClock(this.now);
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

class _RecordingKdf implements PasswordKdf {
  final PasswordKdf _inner = const Argon2PasswordKdf();
  int calls = 0;

  @override
  Future<Uint8List> derive({
    required String password,
    required Uint8List salt,
    required int memoryKiB,
    required int iterations,
    required int parallelism,
  }) {
    calls++;
    return _inner.derive(
      password: password,
      salt: salt,
      memoryKiB: memoryKiB,
      iterations: iterations,
      parallelism: parallelism,
    );
  }
}

void main() {
  late Directory temp;
  late VaultStore store;
  late _FakeClock clock;
  late AttemptTracker tracker;
  late _RecordingKdf kdf;
  late List<({String path, String dbKeyHex})> dbInitCalls;
  late VaultManager manager;

  const passwordA = 'alpha correct horse battery';
  const passwordB = 'bravo copper river lantern';
  const passwordC = 'charlie window mountain tide';

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('vg_manager_test_');
    store = VaultStore(Directory(p.join(temp.path, 'vaults')));
    clock = _FakeClock(DateTime.utc(2026, 6, 1, 12));
    tracker = AttemptTracker(
      file: File(p.join(temp.path, 'attempts.json')),
      clock: clock.call,
    );
    kdf = _RecordingKdf();
    dbInitCalls = [];
    manager = VaultManager(
      store: store,
      crypto: VaultCrypto(kdf: kdf),
      attempts: tracker,
      initializeDatabase: (file, dbKeyHex) async {
        dbInitCalls.add((path: file.path, dbKeyHex: dbKeyHex));
      },
      kdfParamsFactory: KdfParams.forTesting,
    );
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  group('createVault', () {
    test('creates header, folders, and initializes the database', () async {
      final created = await manager.createVault(password: passwordA);

      final vaults = await store.listVaults();
      expect(vaults, hasLength(1));
      final location = vaults.single;
      expect(location.folderId, created.folderId);
      expect(await location.headerFile.exists(), isTrue);
      expect(
        (await location.headerFile.readAsBytes()).length,
        VaultHeader.headerLength,
      );
      expect(await location.blobsDir.exists(), isTrue);
      expect(await location.thumbsDir.exists(), isTrue);
      expect(dbInitCalls, hasLength(1));
      expect(dbInitCalls.single.path, location.dbFile.path);
      expect(dbInitCalls.single.dbKeyHex, matches(RegExp(r'^[0-9a-f]{64}$')));

      final header = await store.readHeader(location);
      expect(header.vaultId, created.header.vaultId);
      expect(header.recoverySlot, isNot(everyElement(0)));
      // Recovery key encodes/parses back.
      expect(
        RecoveryKey.parse(created.recoveryKey.encoded).dataBytes,
        created.recoveryKey.dataBytes,
      );
    });

    test('rejects short passwords and leaves no vault behind', () async {
      await expectLater(
        manager.createVault(password: 'too short'),
        throwsA(isA<WeakPasswordException>()),
      );
      expect(await store.listVaults(), isEmpty);
      expect(dbInitCalls, isEmpty);
    });

    test('failed database init removes the half-created vault', () async {
      final failing = VaultManager(
        store: store,
        crypto: VaultCrypto(kdf: kdf),
        attempts: tracker,
        initializeDatabase:
            (file, dbKeyHex) async => throw StateError('db fail'),
        kdfParamsFactory: KdfParams.forTesting,
      );
      await expectLater(
        failing.createVault(password: passwordA),
        throwsA(isA<StateError>()),
      );
      expect(await store.listVaults(), isEmpty);
    });
  });

  group('unlock', () {
    test('unlocks with the correct password and rejects wrong ones', () async {
      final created = await manager.createVault(password: passwordA);

      expect(
        await manager.unlockWithPassword('wrong password entirely'),
        isNull,
      );
      final unlocked = await manager.unlockWithPassword(passwordA);
      expect(unlocked, isNotNull);
      expect(unlocked!.location.folderId, created.folderId);
      expect(unlocked.header.vaultId, created.header.vaultId);
      expect(unlocked.dbKeyHex, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(
        bytesToHex(unlocked.header.vaultId),
        bytesToHex(created.header.vaultId),
      );
    });

    test('lockout schedule and reset after success', () async {
      await manager.createVault(password: passwordA);

      expect(await manager.unlockWithPassword('wrong one of many'), isNull);
      expect(await tracker.remainingLockout(), Duration.zero);
      expect(await manager.unlockWithPassword('wrong two of many'), isNull);
      expect(await tracker.remainingLockout(), Duration.zero);

      // Third failure triggers a 5-second lockout.
      expect(await manager.unlockWithPassword('wrong three of many'), isNull);
      expect(await tracker.remainingLockout(), const Duration(seconds: 5));

      final kdfCallsBefore = kdf.calls;
      await expectLater(
        manager.unlockWithPassword(passwordA),
        throwsA(isA<LockoutException>()),
      );
      expect(kdf.calls, kdfCallsBefore, reason: 'no KDF work during lockout');

      clock.advance(const Duration(seconds: 6));
      expect(await tracker.remainingLockout(), Duration.zero);
      final unlocked = await manager.unlockWithPassword(passwordA);
      expect(unlocked, isNotNull);

      // Success cleared the counter.
      expect((await tracker.readState()).failures, 0);
      expect(await tracker.remainingLockout(), Duration.zero);
      expect(await manager.unlockWithPassword('wrong again entirely'), isNull);
      expect(await tracker.remainingLockout(), Duration.zero);
    });

    test('both vaults unlock with their own password only', () async {
      final a = await manager.createVault(password: passwordA);
      final b = await manager.createVault(password: passwordB);

      final unlockedA = await manager.unlockWithPassword(passwordA);
      final unlockedB = await manager.unlockWithPassword(passwordB);
      expect(unlockedA!.header.vaultId, a.header.vaultId);
      expect(unlockedB!.header.vaultId, b.header.vaultId);
      expect(unlockedA.location.folderId, isNot(unlockedB.location.folderId));
      expect(await manager.unlockWithPassword(passwordC), isNull);

      // Full symmetry: both headers carry a working recovery slot.
      final headerA = await store.readHeader(unlockedA.location);
      final headerB = await store.readHeader(unlockedB.location);
      expect(headerA.toBytes().length, headerB.toBytes().length);
      expect(headerA.recoverySlot, isNot(everyElement(0)));
      expect(headerB.recoverySlot, isNot(everyElement(0)));
    });

    test('unlock runs KDF against every header (timing parity)', () async {
      await manager.createVault(password: passwordA);
      await manager.createVault(password: passwordB);

      kdf.calls = 0;
      final unlockedA = await manager.unlockWithPassword(passwordA);
      expect(unlockedA, isNotNull);
      expect(
        kdf.calls,
        2,
        reason: 'both headers must be derived even on first match',
      );

      kdf.calls = 0;
      final unlockedB = await manager.unlockWithPassword(passwordB);
      expect(unlockedB, isNotNull);
      expect(kdf.calls, 2);
    });

    test('corrupt header is skipped; other vault still unlocks', () async {
      final created = await manager.createVault(password: passwordA);
      final location = (await store.listVaults()).single;
      await location.headerFile.writeAsBytes(
        utf8.encode('garbage'),
        flush: true,
      );

      expect(await manager.unlockWithPassword(passwordA), isNull);
      expect(created.folderId, location.folderId);

      // A second, valid vault alongside the corrupt one still unlocks.
      await manager.createVault(password: passwordB);
      final unlocked = await manager.unlockWithPassword(passwordB);
      expect(unlocked, isNotNull);
      expect(unlocked!.header.vaultId, isNot(created.header.vaultId));
    });
  });

  group('recovery', () {
    test(
      'recovery key unlocks; recovery slot is independent of password changes',
      () async {
        final created = await manager.createVault(password: passwordA);
        final parsed = RecoveryKey.parse(
          created.recoveryKey.encoded.toLowerCase(),
        );
        final unlocked = await manager.unlockWithRecoveryKey(parsed);
        expect(unlocked, isNotNull);
        expect(unlocked!.header.vaultId, created.header.vaultId);

        final wrongKey = RecoveryKey.generate();
        expect(await manager.unlockWithRecoveryKey(wrongKey), isNull);
      },
    );

    test(
      'password change re-wraps master key; old password fails; recovery works',
      () async {
        final created = await manager.createVault(password: passwordA);
        final unlocked = (await manager.unlockWithPassword(passwordA))!;
        final masterBefore = Uint8List.fromList(unlocked.masterKey);

        final newHeader = await manager.changePassword(
          unlocked: unlocked,
          newPassword: 'delta mountain window lantern',
        );
        expect(newHeader.vaultId, created.header.vaultId);
        expect(
          (await store.readHeader(unlocked.location)).passwordSlot,
          newHeader.passwordSlot,
        );

        expect(await manager.unlockWithPassword(passwordA), isNull);
        final withNew = await manager.unlockWithPassword(
          'delta mountain window lantern',
        );
        expect(withNew, isNotNull);
        expect(withNew!.masterKey, masterBefore);

        final viaRecovery = await manager.unlockWithRecoveryKey(
          created.recoveryKey,
        );
        expect(viaRecovery, isNotNull);
        expect(viaRecovery!.masterKey, masterBefore);

        // Decoy vault is unaffected by the real vault's password change.
        final b = await manager.createVault(password: passwordB);
        expect(await manager.unlockWithPassword(passwordB), isNotNull);
        expect(
          await manager.unlockWithPassword('delta mountain window lantern'),
          isNotNull,
        );
        expect(b.header.vaultId, isNot(created.header.vaultId));
      },
    );

    test('regenerate recovery key requires the current password', () async {
      final created = await manager.createVault(password: passwordA);
      final unlocked = (await manager.unlockWithPassword(passwordA))!;

      expect(
        await manager.regenerateRecoveryKey(
          unlocked: unlocked,
          currentPassword: 'wrong password entirely',
        ),
        isNull,
      );
      // Old recovery key still valid after failed attempt.
      expect(
        await manager.unlockWithRecoveryKey(created.recoveryKey),
        isNotNull,
      );

      final regenerated = await manager.regenerateRecoveryKey(
        unlocked: unlocked,
        currentPassword: passwordA,
      );
      expect(regenerated, isNotNull);
      expect(
        regenerated!.recoveryKey.dataBytes,
        isNot(created.recoveryKey.dataBytes),
      );

      // Old key no longer works; new key does; password does.
      expect(await manager.unlockWithRecoveryKey(created.recoveryKey), isNull);
      final viaNew = await manager.unlockWithRecoveryKey(
        regenerated.recoveryKey,
      );
      expect(viaNew, isNotNull);
      expect(viaNew!.header.vaultId, created.header.vaultId);
      expect(await manager.unlockWithPassword(passwordA), isNotNull);
      expect(
        (await store.readHeader(unlocked.location)).recoverySlot,
        regenerated.header.recoverySlot,
      );
    });
  });

  group('delete vault', () {
    test('verifyPassword checks only the given vault; deleteVault removes its '
        'folder and leaves other vaults intact', () async {
      final a = await manager.createVault(password: passwordA);
      final b = await manager.createVault(password: passwordB);
      final unlockedA = (await manager.unlockWithPassword(passwordA))!;
      final location = unlockedA.location;

      // Put an extra blob in the vault folder to prove recursive deletion.
      final blob = File(p.join(location.blobsDir.path, 'payload.enc'));
      await blob.writeAsBytes([1, 2, 3], flush: true);

      expect(
        await manager.verifyPassword(
          unlocked: unlockedA,
          currentPassword: passwordB,
        ),
        isFalse,
        reason: 'another vault password must not authorize deletion',
      );
      expect(await location.directory.exists(), isTrue);

      expect(
        await manager.verifyPassword(
          unlocked: unlockedA,
          currentPassword: passwordA,
        ),
        isTrue,
      );
      await manager.deleteVault(unlockedA);

      expect(await location.directory.exists(), isFalse);
      expect(await blob.exists(), isFalse);
      final remaining = await store.listVaults();
      expect(remaining.map((l) => l.folderId), [b.folderId]);
      expect(remaining.single.folderId, isNot(a.folderId));
      expect(await manager.unlockWithPassword(passwordA), isNull);
      expect(await manager.unlockWithPassword(passwordB), isNotNull);
    });

    test('deleting the only vault leaves no vaults', () async {
      await manager.createVault(password: passwordA);
      final unlocked = (await manager.unlockWithPassword(passwordA))!;
      await manager.deleteVault(unlocked);
      expect(await store.listVaults(), isEmpty);
      expect(await manager.hasVaults(), isFalse);
    });

    test('biometric enrollment helpers and payload validation', () async {
      final a = await manager.createVault(password: passwordA);
      final b = await manager.createVault(password: passwordB);
      final locations = await store.listVaults();
      final locA = locations.firstWhere((l) => l.folderId == a.folderId);
      final locB = locations.firstWhere((l) => l.folderId == b.folderId);
      await locA.biometricFile.writeAsBytes([1, 2, 3], flush: true);
      await locB.biometricFile.writeAsBytes([4, 5, 6], flush: true);

      expect(
        (await manager.listBiometricVaults()).map((l) => l.folderId).toSet(),
        {a.folderId, b.folderId},
      );
      await manager.clearOtherBiometricEnrollments(locA);
      expect(await locA.biometricFile.exists(), isTrue);
      expect(await locB.biometricFile.exists(), isFalse);

      final unlocked = (await manager.unlockWithPassword(passwordA))!;
      final wrongVault = await manager.unlockWithBiometricPayload(
        location: locA,
        vaultId: Uint8List.fromList(List.filled(16, 9)),
        masterKey: Uint8List.fromList(unlocked.masterKey),
      );
      expect(wrongVault, isNull);

      final good = await manager.unlockWithBiometricPayload(
        location: locA,
        vaultId: Uint8List.fromList(unlocked.header.vaultId),
        masterKey: Uint8List.fromList(unlocked.masterKey),
      );
      expect(good, isNotNull);
      expect(good!.location.folderId, a.folderId);
      expect(good.dbKeyHex, unlocked.dbKeyHex);
      expect(good.header.vaultId, unlocked.header.vaultId);
    });
  });

  group('changePasswordChecked', () {
    test('requires the current password and re-wraps on success', () async {
      await manager.createVault(password: passwordA);
      final unlocked = (await manager.unlockWithPassword(passwordA))!;

      expect(
        await manager.changePasswordChecked(
          unlocked: unlocked,
          currentPassword: 'wrong password entirely',
          newPassword: 'delta mountain window lantern',
        ),
        isNull,
      );
      expect(await manager.unlockWithPassword(passwordA), isNotNull);

      final header = await manager.changePasswordChecked(
        unlocked: unlocked,
        currentPassword: passwordA,
        newPassword: 'delta mountain window lantern',
      );
      expect(header, isNotNull);
      expect(await manager.unlockWithPassword(passwordA), isNull);
      expect(
        await manager.unlockWithPassword('delta mountain window lantern'),
        isNotNull,
      );
    });
  });

  group('AttemptTracker', () {
    test('delays escalate and persist across instances', () async {
      final file = File(p.join(temp.path, 'attempts2.json'));
      final c = _FakeClock(DateTime.utc(2026, 1, 1));
      final t = AttemptTracker(file: file, clock: c.call);

      // 1st, 2nd: no delay. 3rd: 5s. 4th: 15s. 5th: 30s. 6th: 60s. 7th+: 300s.
      final expected = [0, 0, 5, 15, 30, 60, 300, 300];
      for (var i = 0; i < expected.length; i++) {
        final state = await t.recordFailure();
        expect(state.failures, i + 1);
        expect(await t.remainingLockout(), Duration(seconds: expected[i]));
        c.advance(Duration(seconds: expected[i] + 1));
        expect(await t.remainingLockout(), Duration.zero);
      }

      // Persistence: a new tracker sees the same failure count.
      final t2 = AttemptTracker(file: file, clock: c.call);
      expect((await t2.readState()).failures, expected.length);
      await t2.recordSuccess();
      expect((await t2.readState()).failures, 0);
      expect(await file.exists(), isFalse);
    });

    test('corrupt attempt file is treated as zero failures', () async {
      final file = File(p.join(temp.path, 'corrupt.json'));
      await file.writeAsString('{not json');
      final t = AttemptTracker(file: file, clock: clock.call);
      expect((await t.readState()).failures, 0);
      expect(await t.remainingLockout(), Duration.zero);
    });

    test('repeated successful unlock resets lockout state', () async {
      final file = File(p.join(temp.path, 'attempts3.json'));
      final c = _FakeClock(DateTime.utc(2026, 1, 1));
      final t = AttemptTracker(file: file, clock: c.call);
      await t.recordFailure();
      await t.recordFailure();
      await t.recordFailure();
      expect(c.now.add(const Duration(seconds: 5)), isNotNull);
      c.advance(const Duration(seconds: 5));
      await t.recordSuccess();
      // Next failure starts at 0 delay again.
      await t.recordFailure();
      expect(await t.remainingLockout(), Duration.zero);
    });
  });
}
