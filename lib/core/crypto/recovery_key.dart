import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'crypto_exceptions.dart';
import 'secure_bytes.dart';

/// Human-transcribable recovery key: 32 random bytes + 4-byte checksum,
/// rendered as Crockford base32 (no ambiguous characters), grouped by dashes.
class RecoveryKey {
  static const int keyLength = 32;
  static const int checksumLength = 4;
  static const int dataLength = keyLength + checksumLength;
  static const int encodedLength = 58; // ceil(36 * 8 / 5)
  static const String _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  final Uint8List _data; // key || checksum

  RecoveryKey._(this._data);

  factory RecoveryKey.generate() {
    return RecoveryKey._fromKeyBytes(randomBytes(keyLength));
  }

  factory RecoveryKey._fromKeyBytes(Uint8List key) {
    if (key.length != keyLength) {
      throw ArgumentError('Recovery key must be $keyLength bytes');
    }
    final digest = sha256.convert(key).bytes;
    final data = Uint8List(dataLength);
    data.setRange(0, keyLength, key);
    data.setRange(keyLength, dataLength, digest.sublist(0, checksumLength));
    return RecoveryKey._(data);
  }

  /// Rebuilds a key from its raw 36-byte data (key + checksum).
  factory RecoveryKey.fromData(Uint8List data) {
    if (data.length != dataLength) {
      throw const VaultFormatException('Invalid recovery key data');
    }
    final key = data.sublist(0, keyLength);
    final expected = sha256.convert(key).bytes.sublist(0, checksumLength);
    if (!constantTimeEquals(expected, data.sublist(keyLength))) {
      throw const VaultFormatException('Recovery key checksum mismatch');
    }
    return RecoveryKey._(Uint8List.fromList(data));
  }

  /// Parses user input. Returns null when the input is not a valid recovery key
  /// (bad characters, wrong length, or failed checksum).
  static RecoveryKey? tryParse(String input) {
    try {
      return parse(input);
    } on CryptoException {
      return null;
    }
  }

  static RecoveryKey parse(String input) {
    final normalized = _normalize(input);
    if (normalized.length != encodedLength) {
      throw const VaultFormatException('Recovery key has the wrong length');
    }
    final data = _base32Decode(normalized);
    if (data.length != dataLength) {
      throw const VaultFormatException('Recovery key has the wrong length');
    }
    return RecoveryKey.fromData(data);
  }

  /// Raw 32-byte key material. Returns a copy that the caller may wipe.
  Uint8List get keyBytes => Uint8List.fromList(_data.sublist(0, keyLength));

  /// 36-byte payload (key + checksum) used for at-rest encoding if ever needed.
  Uint8List get dataBytes => Uint8List.fromList(_data);

  String get encoded {
    final chars = _base32Encode(_data);
    final buffer = StringBuffer();
    for (var i = 0; i < chars.length; i++) {
      if (i > 0 && i % 5 == 0) buffer.write('-');
      buffer.write(chars[i]);
    }
    return buffer.toString();
  }

  @override
  String toString() => encoded;

  static String _normalize(String input) {
    final upper = input.toUpperCase();
    final sb = StringBuffer();
    for (final rune in upper.runes) {
      final ch = String.fromCharCode(rune);
      if (ch == '-' ||
          ch == ' ' ||
          ch == '_' ||
          ch == '\n' ||
          ch == '\r' ||
          ch == '\t') {
        continue;
      }
      // Crockford aliases.
      if (ch == 'O') {
        sb.write('0');
      } else if (ch == 'I' || ch == 'L') {
        sb.write('1');
      } else {
        sb.write(ch);
      }
    }
    return sb.toString();
  }

  static String _base32Encode(Uint8List data) {
    final out = StringBuffer();
    var buffer = 0;
    var bits = 0;
    for (final byte in data) {
      buffer = (buffer << 8) | byte;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(_alphabet[(buffer >> bits) & 0x1F]);
      }
      buffer &= (1 << bits) - 1;
    }
    if (bits > 0) {
      out.write(_alphabet[(buffer << (5 - bits)) & 0x1F]);
    }
    return out.toString();
  }

  static Uint8List _base32Decode(String input) {
    final bytes = <int>[];
    var buffer = 0;
    var bits = 0;
    for (final ch in input.split('')) {
      final value = _alphabet.indexOf(ch);
      if (value < 0) {
        throw const VaultFormatException(
          'Recovery key contains invalid characters',
        );
      }
      buffer = (buffer << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add((buffer >> bits) & 0xFF);
      }
      buffer &= (1 << bits) - 1;
    }
    // Remaining bits must be zero padding; otherwise the key was mistyped.
    if (bits > 0 && buffer != 0) {
      throw const VaultFormatException('Recovery key is malformed');
    }
    return Uint8List.fromList(bytes);
  }
}

/// Convenience for debug-free logging: never interpolate a RecoveryKey into
/// strings that go to logs.
String redactRecoveryKey(RecoveryKey key) => '[recovery-key redacted]';
