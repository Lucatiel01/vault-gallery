import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Derives the password key with Argon2id. Implementations must return a
/// fresh 32-byte buffer.
abstract class PasswordKdf {
  Future<Uint8List> derive({
    required String password,
    required Uint8List salt,
    required int memoryKiB,
    required int iterations,
    required int parallelism,
  });
}

/// Default KDF: Argon2id run in a background isolate so the UI never blocks.
class Argon2PasswordKdf implements PasswordKdf {
  const Argon2PasswordKdf();

  @override
  Future<Uint8List> derive({
    required String password,
    required Uint8List salt,
    required int memoryKiB,
    required int iterations,
    required int parallelism,
  }) {
    final request = _Argon2Request(
      password: password,
      salt: salt,
      memoryKiB: memoryKiB,
      iterations: iterations,
      parallelism: parallelism,
    );
    return Isolate.run(() => _deriveArgon2(request));
  }
}

class _Argon2Request {
  final String password;
  final Uint8List salt;
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  const _Argon2Request({
    required this.password,
    required this.salt,
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
  });
}

Future<Uint8List> _deriveArgon2(_Argon2Request request) async {
  final argon2 = Argon2id(
    memory: request.memoryKiB,
    iterations: request.iterations,
    parallelism: request.parallelism,
    hashLength: 32,
  );
  final passwordBytes = Uint8List.fromList(utf8.encode(request.password));
  try {
    final key = await argon2.deriveKey(
      secretKey: SecretKey(passwordBytes),
      nonce: request.salt,
    );
    return Uint8List.fromList(await key.extractBytes());
  } finally {
    passwordBytes.fillRange(0, passwordBytes.length, 0);
  }
}
