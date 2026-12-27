import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vault_gallery/app/app.dart';
import 'package:vault_gallery/app/app_controller.dart';
import 'package:vault_gallery/app/app_services.dart';
import 'package:vault_gallery/app/providers.dart';
import 'package:vault_gallery/core/crypto/recovery_key.dart';
import 'package:vault_gallery/core/crypto/vault_crypto.dart';
import 'package:vault_gallery/core/crypto/vault_header.dart';
import 'package:vault_gallery/data/photo_manager_media_source.dart';
import 'package:vault_gallery/data/vault_store.dart';
import 'package:vault_gallery/domain/attempt_tracker.dart';
import 'package:vault_gallery/domain/backup_service.dart';
import 'package:vault_gallery/domain/vault_manager.dart';
import 'package:vault_gallery/domain/models.dart';
import 'package:vault_gallery/presentation/screens/recovery_screen.dart';
import 'package:vault_gallery/presentation/widgets/common.dart';

class _DummyBackupPlatform implements BackupPlatform {
  @override
  Future<String?> pickExportFile({required String suggestedName}) async => null;

  @override
  Future<String?> pickBackupFile() async => null;

  @override
  Future<void> exportVault({
    required String sourceVaultPath,
    required String destinationUri,
  }) async {}

  @override
  Future<void> importVault({
    required String sourceUri,
    required String destinationPath,
  }) async {}

  @override
  Future<void> verifyExportedArchive({required String fileUri}) async {}
}

class _FakeController extends AppController {
  _FakeController(AppServices services, AppState initial)
    : super(services, () {}) {
    state = initial;
  }

  UnlockResult nextUnlock = UnlockResult.wrongPassword;
  VaultCreation? lastCreation;
  String? recoveryError;

  @override
  Future<UnlockResult> unlock(String password) async => nextUnlock;

  @override
  Future<VaultCreation> createVault(String password) async {
    // Synchronous fake so widget tests never wait on Argon2 isolates.
    final header = VaultHeader(
      vaultId: Uint8List(16),
      createdAtMs: 1000,
      kdf: KdfParams.forTesting(),
      passwordSlot: Uint8List(60),
      recoverySlot: Uint8List(60),
    );
    lastCreation = VaultCreation(
      folderId: 'test-folder',
      header: header,
      recoveryKey: RecoveryKey.generate(),
    );
    return lastCreation!;
  }

  @override
  Future<String?> beginRecovery(String input) async {
    final key = RecoveryKey.tryParse(input);
    if (key == null) {
      return 'That recovery key is not valid. Check it for typos.';
    }
    return recoveryError ??
        'That recovery key does not match any vault on this device.';
  }
}

(AppServices, Directory) _makeServices() {
  // Synchronous on purpose: widget tests run under FakeAsync where real
  // async file I/O can stall.
  final temp = Directory.systemTemp.createTempSync('vg_widget_test_');
  final vaultStore = VaultStore(Directory(p.join(temp.path, 'vaults')));
  final tracker = AttemptTracker(
    file: File(p.join(temp.path, 'attempts.json')),
  );
  final manager = VaultManager(
    store: vaultStore,
    crypto: VaultCrypto(),
    attempts: tracker,
    initializeDatabase: (file, key) async {},
    kdfParamsFactory: KdfParams.forTesting,
  );
  final videoTemp = Directory(p.join(temp.path, 'vault_tmp'));
  videoTemp.createSync(recursive: true);
  final services = AppServices(
    vaultStore: vaultStore,
    vaultManager: manager,
    attemptTracker: tracker,
    backupService: BackupService(
      platform: _DummyBackupPlatform(),
      store: vaultStore,
    ),
    mediaSource: PhotoManagerMediaSource(),
    videoTempDir: videoTemp,
    clock: () => DateTime.utc(2026, 6, 1, 12),
  );
  return (services, temp);
}

Future<void> _setPhoneSurface(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  testWidgets('setup flow: validation, recovery key once, enter vault', (
    tester,
  ) async {
    await _setPhoneSurface(tester);
    final (services, temp) = _makeServices();
    addTearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final controller = _FakeController(services, const AppNeedsSetup());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          appControllerProvider.overrideWith((ref) => controller),
        ],
        child: const VaultGalleryApp(),
      ),
    );
    await _settle(tester);

    expect(find.text('Vault Gallery'), findsOneWidget);
    expect(find.text('Create vault'), findsOneWidget);
    expect(find.text('Restore from encrypted backup'), findsOneWidget);

    // Short password rejected by policy.
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'too short');
    await tester.enterText(fields.at(1), 'too short');
    await tester.tap(find.text('Create vault'));
    await tester.pump();
    expect(find.textContaining('at least 12 characters'), findsOneWidget);

    // Valid password but confirmation mismatch.
    await tester.enterText(fields.at(0), 'copper river window lantern');
    await tester.enterText(fields.at(1), 'copper river window lanterns');
    await tester.tap(find.text('Create vault'));
    await tester.pump();
    expect(find.text('The passwords do not match.'), findsOneWidget);

    // Matching strong passwords -> recovery key step.
    await tester.enterText(fields.at(1), 'copper river window lantern');
    await tester.tap(find.text('Create vault'));
    await _settle(tester);

    expect(find.text('Save your recovery key'), findsOneWidget);
    final encoded = controller.lastCreation!.recoveryKey.encoded;
    expect(find.text(encoded), findsOneWidget);

    // Enter vault is disabled until the checkbox is ticked.
    FilledButton enterButton() => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Enter vault'),
    );
    expect(enterButton().onPressed, isNull);

    await tester.tap(find.text('I saved my recovery key'));
    await tester.pump();
    expect(enterButton().onPressed, isNotNull);

    await tester.tap(find.text('Enter vault'));
    await _settle(tester);
    expect(
      find.textContaining('Vault created, but opening it failed'),
      findsOneWidget,
    );
  });

  testWidgets('unlock screen rejects wrong password and reports errors', (
    tester,
  ) async {
    await _setPhoneSurface(tester);
    final (services, temp) = _makeServices();
    addTearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final controller = _FakeController(services, const AppLocked())
      ..nextUnlock = UnlockResult.wrongPassword;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          appControllerProvider.overrideWith((ref) => controller),
        ],
        child: const VaultGalleryApp(),
      ),
    );
    await _settle(tester);

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Forgot password? Use recovery key'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'wrong password entirely');
    await tester.tap(find.text('Open vault'));
    await _settle(tester);

    expect(find.text('Wrong password. Try again.'), findsOneWidget);
  });

  testWidgets('unlock screen shows lockout countdown when locked out', (
    tester,
  ) async {
    await _setPhoneSurface(tester);
    final (services, temp) = _makeServices();
    addTearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });
    // Three failures without advancing the clock -> 5s lockout.
    await services.attemptTracker.recordFailure();
    await services.attemptTracker.recordFailure();
    await services.attemptTracker.recordFailure();
    final controller = _FakeController(services, const AppLocked())
      ..nextUnlock = UnlockResult.success;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          appControllerProvider.overrideWith((ref) => controller),
        ],
        child: const VaultGalleryApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      find.textContaining('Too many attempts. Try again in'),
      findsOneWidget,
    );

    // Tear down before timers fire to avoid pending-timer failures.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  group('multi-select widgets', () {
    VaultItem makeItem() => VaultItem(
      id: 'item-1',
      kind: ItemKind.photo,
      title: 'Beach.jpg',
      mimeType: 'image/jpeg',
      sizeBytes: 1234,
      sha256: Uint8List(32),
      width: 100,
      height: 100,
      durationMs: null,
      takenAtMs: null,
      importedAtMs: 1,
      isFavorite: false,
      trashedAtMs: null,
      fileKeyWrapped: Uint8List(60),
      blobFile: 'blob.enc',
      thumbFile: null,
    );

    testWidgets('MediaGridTile renders selection state and fires callbacks', (
      tester,
    ) async {
      var taps = 0;
      var longs = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 120,
                  height: 120,
                  child: MediaGridTile(
                    item: makeItem(),
                    selecting: true,
                    selected: true,
                    onTap: () => taps++,
                    onLongPress: () => longs++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await tester.tap(find.byType(MediaGridTile));
      await tester.longPress(find.byType(MediaGridTile));
      expect(taps, 1);
      expect(longs, 1);

      // Unselected tiles in selection mode show an empty indicator.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 120,
                  height: 120,
                  child: MediaGridTile(
                    item: makeItem(),
                    selecting: true,
                    selected: false,
                    onTap: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.check_rounded), findsNothing);
    });

    testWidgets(
      'SelectionBottomBar: enabled action fires, null action is inert',
      (tester) async {
        var added = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              bottomNavigationBar: SelectionBottomBar(
                actions: [
                  const SelectionAction(
                    icon: Icons.favorite_border_rounded,
                    label: 'Favorite',
                    onTap: null,
                  ),
                  SelectionAction(
                    icon: Icons.collections_bookmark_outlined,
                    label: 'Add to album',
                    onTap: () => added++,
                  ),
                  SelectionAction(
                    icon: Icons.delete_outline_rounded,
                    label: 'Move to trash',
                    destructive: true,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.text('Favorite'), findsOneWidget);
        await tester.tap(find.text('Add to album'));
        expect(added, 1);
        await tester.tap(find.text('Favorite'));
        expect(added, 1);
        expect(find.text('Move to trash'), findsOneWidget);
      },
    );
  });

  testWidgets('recovery screen validates key format and unknown keys', (
    tester,
  ) async {
    await _setPhoneSurface(tester);
    final (services, temp) = _makeServices();
    addTearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final controller = _FakeController(services, const AppLocked());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          appControllerProvider.overrideWith((ref) => controller),
        ],
        child: const MaterialApp(home: RecoveryScreen()),
      ),
    );
    await _settle(tester);

    expect(find.text('Enter your recovery key'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'not a recovery key');
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(find.textContaining('not valid'), findsOneWidget);

    // Well-formed key with no matching vault on this device.
    await tester.enterText(
      find.byType(TextField),
      RecoveryKey.generate().encoded,
    );
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(find.textContaining('does not match any vault'), findsOneWidget);
  });
}
