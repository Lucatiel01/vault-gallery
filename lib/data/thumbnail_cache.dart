import 'dart:collection';
import 'dart:typed_data';

/// Bounded in-memory LRU for decrypted thumbnails. Never written to disk and
/// cleared whenever the vault locks.
class ThumbnailCache {
  final int capacity;
  final LinkedHashMap<String, Uint8List> _entries = LinkedHashMap();

  ThumbnailCache({this.capacity = 240});

  int get length => _entries.length;

  Uint8List? get(String itemId) {
    final value = _entries.remove(itemId);
    if (value == null) return null;
    _entries[itemId] = value; // most recently used
    return value;
  }

  void put(String itemId, Uint8List bytes) {
    _entries.remove(itemId);
    _entries[itemId] = bytes;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  void remove(String itemId) => _entries.remove(itemId);

  void clear() => _entries.clear();
}
