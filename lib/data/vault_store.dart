import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/crypto/secure_bytes.dart';
import '../core/crypto/vault_header.dart';

/// Paths for one vault folder: `vaults/<random-folder-id>/`.
class VaultLocation {
  final String folderId;
  final Directory directory;

  VaultLocation({required this.folderId, required this.directory});

  File get headerFile =>
      File(p.join(directory.path, VaultStore.headerFileName));
  File get dbFile => File(p.join(directory.path, VaultStore.dbFileName));
  File get biometricFile =>
      File(p.join(directory.path, VaultStore.biometricFileName));
  Directory get blobsDir => Directory(p.join(directory.path, 'blobs'));
  Directory get thumbsDir => Directory(p.join(directory.path, 'thumbs'));

  File blobFile(String fileName) =>
      File(p.join(blobsDir.path, p.basename(fileName)));
  File thumbFile(String fileName) =>
      File(p.join(thumbsDir.path, p.basename(fileName)));
}

/// Owns the on-disk vault folders. Folder names are random and unrelated to
/// the vault id inside the header.
class VaultStore {
  static const String headerFileName = 'header.bin';
  static const String dbFileName = 'vault.db';
  static const String biometricFileName = 'biometric.bin';

  final Directory vaultsRoot;

  VaultStore(this.vaultsRoot);

  Future<void> ensureRoot() async {
    if (!await vaultsRoot.exists()) {
      await vaultsRoot.create(recursive: true);
    }
  }

  Future<List<VaultLocation>> listVaults() async {
    if (!await vaultsRoot.exists()) return const [];
    final out = <VaultLocation>[];
    await for (final entity in vaultsRoot.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final location = VaultLocation(
        folderId: p.basename(entity.path),
        directory: entity,
      );
      if (await location.headerFile.exists()) {
        out.add(location);
      }
    }
    out.sort((a, b) => a.folderId.compareTo(b.folderId));
    return out;
  }

  Future<VaultLocation> createVault({required VaultHeader header}) async {
    await ensureRoot();
    late VaultLocation location;
    for (var attempt = 0; attempt < 8; attempt++) {
      final folderId = bytesToHex(randomBytes(16));
      final dir = Directory(p.join(vaultsRoot.path, folderId));
      if (await dir.exists()) continue;
      await dir.create(recursive: true);
      location = VaultLocation(folderId: folderId, directory: dir);
      break;
    }
    await location.blobsDir.create(recursive: true);
    await location.thumbsDir.create(recursive: true);
    await writeHeader(location, header);
    return location;
  }

  Future<VaultHeader> readHeader(VaultLocation location) async {
    final bytes = await location.headerFile.readAsBytes();
    return VaultHeader.fromBytes(bytes);
  }

  /// Writes the header atomically via a temp file + rename.
  Future<void> writeHeader(VaultLocation location, VaultHeader header) async {
    final tmp = File('${location.headerFile.path}.tmp');
    await tmp.writeAsBytes(header.toBytes(), flush: true);
    if (await location.headerFile.exists()) {
      await location.headerFile.delete();
    }
    await tmp.rename(location.headerFile.path);
  }

  Future<void> deleteVault(VaultLocation location) async {
    if (await location.directory.exists()) {
      await location.directory.delete(recursive: true);
    }
  }
}
