import 'dart:convert';
import 'dart:typed_data';

import 'crypto_exceptions.dart';
import 'key_hierarchy.dart';
import 'recovery_key.dart';
import 'secure_bytes.dart';

/// Argon2id parameters stored in the vault header.
class KdfParams {
  static const int algorithmArgon2id = 1;
  static const int saltLength = 16;
  static const int keyLength = 32;
  static const int defaultMemoryKiB = 64 * 1024; // 64 MiB
  // Tuned on the Honor phone: pure-Dart Argon2id at 64 MiB / 3 iterations took
  // ~2.5 s per KDF. Two iterations keeps a comfortably above-OWASP work factor
  // and brings one KDF to roughly 1.5 s.
  static const int defaultIterations = 2;
  static const int defaultParallelism = 1;

  final int algorithm;
  final int memoryKiB;
  final int iterations;
  final int parallelism;
  final Uint8List salt;

  const KdfParams({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
    required this.salt,
    this.algorithm = algorithmArgon2id,
  });

  factory KdfParams.generate({
    int memoryKiB = defaultMemoryKiB,
    int iterations = defaultIterations,
    int parallelism = defaultParallelism,
  }) {
    return KdfParams(
      memoryKiB: memoryKiB,
      iterations: iterations,
      parallelism: parallelism,
      salt: randomBytes(saltLength),
    );
  }

  /// Fast parameters for unit tests only. Never use in production.
  factory KdfParams.forTesting() {
    return KdfParams(
      memoryKiB: 1024,
      iterations: 1,
      parallelism: 1,
      salt: randomBytes(saltLength),
    );
  }

  bool get isPlausible {
    if (algorithm != algorithmArgon2id) return false;
    if (salt.length != saltLength) return false;
    if (parallelism < 1 || parallelism > 8) return false;
    if (memoryKiB < 8 * parallelism) return false;
    if (memoryKiB > 1024 * 1024) return false; // 1 GiB upper bound
    if (iterations < 1 || iterations > 100) return false;
    return true;
  }

  KdfParams copyWith({Uint8List? salt, int? memoryKiB, int? iterations}) {
    return KdfParams(
      algorithm: algorithm,
      memoryKiB: memoryKiB ?? this.memoryKiB,
      iterations: iterations ?? this.iterations,
      parallelism: parallelism,
      salt: salt ?? this.salt,
    );
  }
}

/// Fixed-size, unencrypted vault header (256 bytes). Every vault uses the
/// exact same layout, including the decoy vault.
///
/// Layout:
///   0..4    magic "VGH1"
///   4..6    format version (uint16)
///   6..8    reserved
///   8..24   vault id (16 random bytes)
///   24..32  created_at (ms since epoch, uint64)
///   32..36  kdf algorithm id (uint32)
///   36..40  kdf memory KiB (uint32)
///   40..44  kdf iterations (uint32)
///   44..48  kdf parallelism (uint32)
///   48..64  kdf salt (16 bytes)
///   64..128 password slot (60-byte wrapped master key + 4 reserved zero bytes)
///   128..192 recovery slot (same)
///   192..256 reserved zero bytes
class VaultHeader {
  static const int headerLength = 256;
  static const List<int> magicBytes = [0x56, 0x47, 0x48, 0x31]; // 'VGH1'
  static const int formatVersion = 1;
  static const int vaultIdLength = 16;
  static const int slotAreaLength = 64;
  static const int slotLength = KeyWrapper.wrappedKeyLength; // 60

  static const int _offMagic = 0;
  static const int _offVersion = 4;
  static const int _offVaultId = 8;
  static const int _offCreatedAt = 24;
  static const int _offKdfAlg = 32;
  static const int _offKdfMemory = 36;
  static const int _offKdfIterations = 40;
  static const int _offKdfParallelism = 44;
  static const int _offKdfSalt = 48;
  static const int _offPasswordSlot = 64;
  static const int _offRecoverySlot = 128;

  final int version;
  final Uint8List vaultId;
  final int createdAtMs;
  final KdfParams kdf;
  final Uint8List passwordSlot;
  final Uint8List recoverySlot;

  VaultHeader({
    required this.vaultId,
    required this.createdAtMs,
    required this.kdf,
    required this.passwordSlot,
    required this.recoverySlot,
    this.version = formatVersion,
  }) {
    if (vaultId.length != vaultIdLength) {
      throw const VaultFormatException('Vault id must be 16 bytes');
    }
    if (passwordSlot.length != slotLength ||
        recoverySlot.length != slotLength) {
      throw const VaultFormatException('Wrapped key slots must be 60 bytes');
    }
    if (!kdf.isPlausible) {
      throw const VaultFormatException('KDF parameters are invalid');
    }
  }

  VaultHeader copyWith({
    KdfParams? kdf,
    Uint8List? passwordSlot,
    Uint8List? recoverySlot,
  }) {
    return VaultHeader(
      version: version,
      vaultId: vaultId,
      createdAtMs: createdAtMs,
      kdf: kdf ?? this.kdf,
      passwordSlot: passwordSlot ?? this.passwordSlot,
      recoverySlot: recoverySlot ?? this.recoverySlot,
    );
  }

  /// AAD binding the password slot to all KDF metadata.
  Uint8List passwordSlotAad() =>
      passwordSlotAadFor(vaultId: vaultId, createdAtMs: createdAtMs, kdf: kdf);

  /// AAD binding the recovery slot to vault identity only.
  ///
  /// Deliberately excludes password KDF parameters so that changing the
  /// password (new salt/params) does not invalidate the recovery slot.
  Uint8List recoverySlotAad() =>
      recoverySlotAadFor(vaultId: vaultId, createdAtMs: createdAtMs);

  static Uint8List passwordSlotAadFor({
    required Uint8List vaultId,
    required int createdAtMs,
    required KdfParams kdf,
  }) {
    final builder = BytesBuilder(copy: false);
    builder.add(utf8.encode('vault-gallery/header-v1/password'));
    builder.add(vaultId);
    builder.add(_int64(createdAtMs));
    builder.add(_uint32(kdf.algorithm));
    builder.add(_uint32(kdf.memoryKiB));
    builder.add(_uint32(kdf.iterations));
    builder.add(_uint32(kdf.parallelism));
    builder.add(kdf.salt);
    return builder.toBytes();
  }

  static Uint8List recoverySlotAadFor({
    required Uint8List vaultId,
    required int createdAtMs,
  }) {
    final builder = BytesBuilder(copy: false);
    builder.add(utf8.encode('vault-gallery/header-v1/recovery'));
    builder.add(vaultId);
    builder.add(_int64(createdAtMs));
    return builder.toBytes();
  }

  Uint8List toBytes() {
    final out = Uint8List(headerLength);
    final view = ByteData.view(out.buffer);
    out.setRange(_offMagic, _offMagic + 4, magicBytes);
    Bin.writeUint16(view, _offVersion, version);
    out.setRange(_offVaultId, _offVaultId + vaultIdLength, vaultId);
    Bin.writeUint64(view, _offCreatedAt, createdAtMs);
    Bin.writeUint32(view, _offKdfAlg, kdf.algorithm);
    Bin.writeUint32(view, _offKdfMemory, kdf.memoryKiB);
    Bin.writeUint32(view, _offKdfIterations, kdf.iterations);
    Bin.writeUint32(view, _offKdfParallelism, kdf.parallelism);
    out.setRange(_offKdfSalt, _offKdfSalt + KdfParams.saltLength, kdf.salt);
    out.setRange(_offPasswordSlot, _offPasswordSlot + slotLength, passwordSlot);
    out.setRange(_offRecoverySlot, _offRecoverySlot + slotLength, recoverySlot);
    return out;
  }

  static VaultHeader fromBytes(Uint8List bytes) {
    if (bytes.length != headerLength) {
      throw const VaultFormatException('Header has the wrong length');
    }
    for (var i = 0; i < 4; i++) {
      if (bytes[_offMagic + i] != magicBytes[i]) {
        throw const VaultFormatException('Header magic mismatch');
      }
    }
    final version = Bin.readUint16(bytes, _offVersion);
    if (version != formatVersion) {
      throw VaultFormatException('Unsupported header version: $version');
    }
    final vaultId = Uint8List.fromList(
      bytes.sublist(_offVaultId, _offVaultId + vaultIdLength),
    );
    final createdAtMs = Bin.readUint64(bytes, _offCreatedAt);
    final kdf = KdfParams(
      algorithm: Bin.readUint32(bytes, _offKdfAlg),
      memoryKiB: Bin.readUint32(bytes, _offKdfMemory),
      iterations: Bin.readUint32(bytes, _offKdfIterations),
      parallelism: Bin.readUint32(bytes, _offKdfParallelism),
      salt: Uint8List.fromList(
        bytes.sublist(_offKdfSalt, _offKdfSalt + KdfParams.saltLength),
      ),
    );
    final passwordSlot = Uint8List.fromList(
      bytes.sublist(_offPasswordSlot, _offPasswordSlot + slotLength),
    );
    final recoverySlot = Uint8List.fromList(
      bytes.sublist(_offRecoverySlot, _offRecoverySlot + slotLength),
    );
    return VaultHeader(
      version: version,
      vaultId: vaultId,
      createdAtMs: createdAtMs,
      kdf: kdf,
      passwordSlot: passwordSlot,
      recoverySlot: recoverySlot,
    );
  }

  static Uint8List _uint32(int value) {
    final b = Uint8List(4);
    ByteData.view(b.buffer).setUint32(0, value, Endian.big);
    return b;
  }

  static Uint8List _int64(int value) {
    final b = Uint8List(8);
    ByteData.view(b.buffer).setUint64(0, value, Endian.big);
    return b;
  }
}

/// Result of creating a new vault's cryptographic material.
class CreatedVaultCrypto {
  final VaultHeader header;
  final RecoveryKey recoveryKey;
  final Uint8List masterKey;
  final VaultSubkeys subkeys;

  const CreatedVaultCrypto({
    required this.header,
    required this.recoveryKey,
    required this.masterKey,
    required this.subkeys,
  });
}

/// Keys derived for an unlocked vault.
class UnlockedVaultKeys {
  final VaultHeader header;
  final Uint8List masterKey;
  final VaultSubkeys subkeys;

  const UnlockedVaultKeys({
    required this.header,
    required this.masterKey,
    required this.subkeys,
  });
}
