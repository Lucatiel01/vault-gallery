import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../core/crypto/key_hierarchy.dart';
import '../core/crypto/secure_bytes.dart';
import '../core/crypto/vault_header.dart';
import '../data/blob_store.dart';
import '../data/db/app_database.dart';
import '../data/db/database_connection.dart';
import '../data/db/drift_vault_repository.dart';
import '../data/vault_store.dart';
import 'vault_manager.dart';

/// A live, unlocked vault session. Everything that must disappear on lock is
/// owned here: the DB handle (with derived subkeys), master key, blob store.
class VaultSession {
  final VaultLocation location;
  final VaultSubkeys subkeys;
  VaultHeader header;
  final Uint8List masterKey;
  final String dbKeyHex;
  final AppDatabase database;
  final DriftVaultRepository repository;
  final BlobStore blobStore;
  bool _closed = false;

  VaultSession._({
    required this.location,
    required this.subkeys,
    required this.header,
    required this.masterKey,
    required this.dbKeyHex,
    required this.database,
    required this.repository,
    required this.blobStore,
  });

  bool get isClosed => _closed;

  SecretKey get wrapKey => subkeys.wrapKey;

  UnlockedKeys toUnlockedKeys() => UnlockedKeys(
    location: location,
    header: header,
    masterKey: masterKey,
    subkeys: subkeys,
    dbKeyHex: dbKeyHex,
  );

  static Future<VaultSession> open({
    required UnlockedKeys unlocked,
    AppDatabase Function(File dbFile, String dbKeyHex)? openDatabase,
  }) async {
    final opener = openDatabase ?? openVaultDatabase;
    final db = opener(unlocked.location.dbFile, unlocked.dbKeyHex);
    try {
      // Triggers schema creation/migration and surfaces a wrong key early.
      await db.customSelect('SELECT 1').get();
    } catch (_) {
      await db.close();
      rethrow;
    }
    final repository = DriftVaultRepository(db);
    final blobStore = BlobStore(
      location: unlocked.location,
      wrapKey: unlocked.wrapKey,
      vaultId: unlocked.header.vaultId,
    );
    return VaultSession._(
      location: unlocked.location,
      subkeys: unlocked.subkeys,
      header: unlocked.header,
      masterKey: unlocked.masterKey,
      dbKeyHex: unlocked.dbKeyHex,
      database: db,
      repository: repository,
      blobStore: blobStore,
    );
  }

  /// Closes the DB and drops key material. Idempotent.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await database.close();
    } finally {
      wipeBytes(masterKey);
    }
  }
}
