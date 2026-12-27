import 'dart:math';
import 'dart:typed_data';

final Random _secureRandom = Random.secure();

/// Cryptographically secure random bytes from the platform RNG.
Uint8List randomBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = _secureRandom.nextInt(256);
  }
  return out;
}

/// Best-effort overwrite of a mutable byte buffer.
///
/// Dart and the GC make true zeroization impossible (copies may exist), but
/// wiping buffers we own shortens the lifetime of key material.
void wipeBytes(Uint8List? bytes) {
  if (bytes == null) return;
  bytes.fillRange(0, bytes.length, 0);
}

/// Length-independent comparison for secrets and tags.
bool constantTimeEquals(List<int> a, List<int> b) {
  final maxLength = a.length > b.length ? a.length : b.length;
  var diff = a.length ^ b.length;
  for (var i = 0; i < maxLength; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    diff |= av ^ bv;
  }
  return diff == 0;
}

String bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

Uint8List? hexToBytes(String hex) {
  final clean = hex.trim().toLowerCase();
  if (clean.length.isOdd) return null;
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final byte = int.tryParse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) return null;
    out[i] = byte;
  }
  return out;
}

BigInt _readBigInt(Uint8List bytes, int offset, int length) {
  var value = BigInt.zero;
  for (var i = 0; i < length; i++) {
    value = (value << 8) | BigInt.from(bytes[offset + i]);
  }
  return value;
}

/// Big-endian integer helpers shared by the binary formats.
final class Bin {
  static void writeUint32(ByteData view, int offset, int value) {
    view.setUint32(offset, value, Endian.big);
  }

  static void writeUint64(ByteData view, int offset, int value) {
    view.setUint64(offset, value, Endian.big);
  }

  static int readUint32(Uint8List bytes, int offset) {
    return ByteData.sublistView(
      bytes,
      offset,
      offset + 4,
    ).getUint32(0, Endian.big);
  }

  static int readUint64(Uint8List bytes, int offset) {
    return ByteData.sublistView(
      bytes,
      offset,
      offset + 8,
    ).getUint64(0, Endian.big);
  }

  static void writeUint16(ByteData view, int offset, int value) {
    view.setUint16(offset, value, Endian.big);
  }

  static int readUint16(Uint8List bytes, int offset) {
    return ByteData.sublistView(
      bytes,
      offset,
      offset + 2,
    ).getUint16(0, Endian.big);
  }

  static BigInt readUint64Big(Uint8List bytes, int offset) =>
      _readBigInt(bytes, offset, 8);
}
