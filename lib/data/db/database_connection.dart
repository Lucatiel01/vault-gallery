import 'dart:io';

import 'package:drift/native.dart';
import 'package:sqlcipher_flutter_libs/sqlcipher_flutter_libs.dart';
import 'package:sqlite3/open.dart';

import 'app_database.dart';
import 'sql_functions.dart';

/// Opens an encrypted vault database with SQLCipher.
///
/// [dbKeyHex] is the 64-hex-char raw HKDF-derived DB key, so SQLCipher does not
/// apply its own KDF on top.
AppDatabase openVaultDatabase(File dbFile, String dbKeyHex) {
  if (dbKeyHex.length != 64) {
    throw ArgumentError('dbKeyHex must be 64 hex characters');
  }
  open.overrideFor(OperatingSystem.android, openCipherOnAndroid);

  final executor = NativeDatabase.createInBackground(
    dbFile,
    isolateSetup: () {
      open.overrideFor(OperatingSystem.android, openCipherOnAndroid);
    },
    setup: (rawDb) {
      rawDb.execute("PRAGMA key = \"x'$dbKeyHex'\";");
      final cipherVersion = rawDb.select('PRAGMA cipher_version;');
      final version =
          cipherVersion.isEmpty
              ? ''
              : (cipherVersion.first.values.first?.toString() ?? '');
      if (version.isEmpty) {
        throw StateError('SQLCipher is not available in this build');
      }
      // Must be set before the first table is created.
      rawDb.execute('PRAGMA auto_vacuum = INCREMENTAL;');
      rawDb.execute('PRAGMA secure_delete = ON;');
      rawDb.execute('PRAGMA foreign_keys = ON;');
      rawDb.execute('PRAGMA journal_mode = WAL;');
      rawDb.execute('PRAGMA synchronous = FULL;');
      rawDb.execute('PRAGMA busy_timeout = 5000;');
      registerVaultSqlFunctions(rawDb);
    },
  );
  return AppDatabase(executor);
}

/// Opens the DB once with the derived key to create/migrate the schema, then
/// closes it. Used right after creating a vault, before recovery-key display.
Future<void> initializeVaultDatabase(File dbFile, String dbKeyHex) async {
  final db = openVaultDatabase(dbFile, dbKeyHex);
  try {
    await db.customSelect('SELECT 1').get();
  } finally {
    await db.close();
  }
}
