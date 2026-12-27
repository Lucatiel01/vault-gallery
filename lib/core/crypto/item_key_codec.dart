import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'key_hierarchy.dart';

/// Wraps/unwraps per-item file keys with the vault's wrap key.
///
/// The AAD binds the wrapped key to the vault id and the item id, so wrapped
/// keys cannot be moved between items or vaults.
class ItemKeyCodec {
  static Uint8List aadFor({
    required Uint8List vaultId,
    required String itemId,
  }) {
    final builder = BytesBuilder(copy: false);
    builder.add(utf8.encode('vault-gallery/item-key-v1'));
    builder.add(vaultId);
    builder.add(utf8.encode(itemId));
    return builder.toBytes();
  }

  static Future<Uint8List> wrap({
    required Uint8List itemKey,
    required SecretKey wrapKey,
    required Uint8List vaultId,
    required String itemId,
  }) {
    return KeyWrapper.wrap(
      keyBytes: itemKey,
      wrappingKey: wrapKey,
      aad: aadFor(vaultId: vaultId, itemId: itemId),
      expectedLength: 32,
    );
  }

  static Future<Uint8List> unwrap({
    required Uint8List wrapped,
    required SecretKey wrapKey,
    required Uint8List vaultId,
    required String itemId,
  }) {
    return KeyWrapper.unwrap(
      wrapped: wrapped,
      wrappingKey: wrapKey,
      aad: aadFor(vaultId: vaultId, itemId: itemId),
      expectedLength: 32,
    );
  }
}
