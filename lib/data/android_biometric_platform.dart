import 'package:flutter/services.dart';

import '../domain/biometric_service.dart';

/// Android platform channel bridge for Keystore-backed biometric unlock.
/// Implemented in MainActivity.kt (BiometricPrompt + AndroidKeyStore).
class AndroidBiometricPlatform implements BiometricPlatform {
  static const MethodChannel _channel = MethodChannel(
    'vault_gallery/biometric',
  );

  @override
  Future<BiometricStatus> status() async {
    try {
      final raw = await _channel.invokeMethod<String>('status');
      switch (raw) {
        case 'available':
          return BiometricStatus.available;
        case 'none_enrolled':
          return BiometricStatus.noneEnrolled;
        case 'no_hardware':
          return BiometricStatus.noHardware;
        case 'unsupported':
          return BiometricStatus.unsupported;
        default:
          return BiometricStatus.unavailable;
      }
    } on MissingPluginException {
      return BiometricStatus.unsupported;
    } catch (_) {
      return BiometricStatus.unavailable;
    }
  }

  @override
  Future<Uint8List> encrypt(Uint8List plaintext) async {
    try {
      final result = await _channel.invokeMethod<Uint8List>('encrypt', {
        'data': plaintext,
      });
      if (result == null || result.isEmpty) {
        throw const BiometricException('failed');
      }
      return result;
    } on PlatformException catch (e) {
      throw BiometricException(e.code, e.message);
    } on MissingPluginException {
      throw const BiometricException('unsupported');
    }
  }

  @override
  Future<Uint8List> decrypt(Uint8List ciphertext) async {
    try {
      final result = await _channel.invokeMethod<Uint8List>('decrypt', {
        'data': ciphertext,
      });
      if (result == null || result.isEmpty) {
        throw const BiometricException('failed');
      }
      return result;
    } on PlatformException catch (e) {
      throw BiometricException(e.code, e.message);
    } on MissingPluginException {
      throw const BiometricException('unsupported');
    }
  }

  @override
  Future<void> deleteKey() async {
    try {
      await _channel.invokeMethod<void>('deleteKey');
    } on MissingPluginException {
      // Not on Android/test environment.
    } catch (_) {
      // Best effort cleanup.
    }
  }
}
