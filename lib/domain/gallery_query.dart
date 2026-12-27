import 'models.dart';

/// Sort orders available in the gallery, with the value persisted in vault
/// settings so the choice survives restarts.
enum GallerySort {
  takenNewest('taken_desc', 'Newest first', groupedByDay: true),
  takenOldest('taken_asc', 'Oldest first', groupedByDay: true),
  importedNewest('imported_desc', 'Recently imported', groupedByDay: true),
  importedOldest('imported_asc', 'Oldest imported', groupedByDay: true),
  nameAsc('name_asc', 'Name A–Z'),
  nameDesc('name_desc', 'Name Z–A'),
  sizeLargest('size_desc', 'Largest first'),
  sizeSmallest('size_asc', 'Smallest first'),
  durationLongest('duration_desc', 'Longest duration');

  const GallerySort(this.settingValue, this.label, {this.groupedByDay = false});

  final String settingValue;
  final String label;
  final bool groupedByDay;

  static GallerySort fromSetting(String? value) {
    for (final sort in values) {
      if (sort.settingValue == value) return sort;
    }
    return GallerySort.takenNewest;
  }

  /// Timestamp used for date headers when the list is grouped by day.
  int groupTimeMs(VaultItem item) {
    switch (this) {
      case GallerySort.importedNewest:
      case GallerySort.importedOldest:
        return item.importedAtMs;
      default:
        return item.sortTimeMs;
    }
  }
}

/// Filters applied to the timeline. All criteria combine with AND; search
/// matches titles (case-insensitive) and, when [searchNoteBodies] is on,
/// decrypted note bodies via [matchedNoteBodyIds].
class GalleryQuery {
  final Set<ItemKind> kinds;
  final bool favoritesOnly;
  final int? startMs;
  final int? endMs;
  final String query;
  final bool searchNoteBodies;
  final Set<String> matchedNoteBodyIds;

  const GalleryQuery({
    required this.kinds,
    this.favoritesOnly = false,
    this.startMs,
    this.endMs,
    this.query = '',
    this.searchNoteBodies = false,
    this.matchedNoteBodyIds = const <String>{},
  });

  bool get isActive =>
      kinds.length != 2 ||
      !kinds.contains(ItemKind.photo) ||
      !kinds.contains(ItemKind.video) ||
      favoritesOnly ||
      startMs != null ||
      endMs != null ||
      query.trim().isNotEmpty;

  bool matches(VaultItem item) {
    if (!kinds.contains(item.kind)) return false;
    if (favoritesOnly && !item.isFavorite) return false;
    if (startMs != null || endMs != null) {
      final time = item.sortTimeMs;
      if (startMs != null && time < startMs!) return false;
      if (endMs != null && time > endMs!) return false;
    }
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (item.title.toLowerCase().contains(q)) return true;
    if (searchNoteBodies &&
        item.kind == ItemKind.note &&
        matchedNoteBodyIds.contains(item.id)) {
      return true;
    }
    return false;
  }

  List<VaultItem> apply(Iterable<VaultItem> items) =>
      items.where(matches).toList(growable: false);
}

List<VaultItem> sortGalleryItems(Iterable<VaultItem> items, GallerySort sort) {
  final out = List<VaultItem>.of(items);
  out.sort((a, b) => _compare(a, b, sort));
  return out;
}

int _compare(VaultItem a, VaultItem b, GallerySort sort) {
  int tieBreak() {
    final byName = _compareNames(a, b);
    return byName != 0 ? byName : a.id.compareTo(b.id);
  }

  switch (sort) {
    case GallerySort.takenNewest:
      final c = b.sortTimeMs.compareTo(a.sortTimeMs);
      return c != 0 ? c : tieBreak();
    case GallerySort.takenOldest:
      final c = a.sortTimeMs.compareTo(b.sortTimeMs);
      return c != 0 ? c : tieBreak();
    case GallerySort.importedNewest:
      final c = b.importedAtMs.compareTo(a.importedAtMs);
      return c != 0 ? c : tieBreak();
    case GallerySort.importedOldest:
      final c = a.importedAtMs.compareTo(b.importedAtMs);
      return c != 0 ? c : tieBreak();
    case GallerySort.nameAsc:
      final c = _compareNames(a, b);
      return c != 0 ? c : a.id.compareTo(b.id);
    case GallerySort.nameDesc:
      final c = _compareNames(b, a);
      return c != 0 ? c : a.id.compareTo(b.id);
    case GallerySort.sizeLargest:
      final c = b.sizeBytes.compareTo(a.sizeBytes);
      return c != 0 ? c : tieBreak();
    case GallerySort.sizeSmallest:
      final c = a.sizeBytes.compareTo(b.sizeBytes);
      return c != 0 ? c : tieBreak();
    case GallerySort.durationLongest:
      final ad = a.durationMs;
      final bd = b.durationMs;
      if (ad == null && bd == null) return tieBreak();
      if (ad == null) return 1; // items without duration last
      if (bd == null) return -1;
      final c = bd.compareTo(ad);
      return c != 0 ? c : tieBreak();
  }
}

/// Ordering options for the Notes tab.
enum NotesSort {
  updatedDesc('updated_desc', 'Recently updated'),
  createdDesc('created_desc', 'Recently created'),
  titleAsc('title_asc', 'Title A–Z');

  const NotesSort(this.settingValue, this.label);
  final String settingValue;
  final String label;

  static NotesSort fromSetting(String? value) {
    for (final sort in values) {
      if (sort.settingValue == value) return sort;
    }
    return NotesSort.updatedDesc;
  }
}

/// Pinned notes always come first; within each group the selected order applies.
List<VaultItem> sortNotes(Iterable<VaultItem> notes, NotesSort sort) {
  final out = List<VaultItem>.of(notes);
  int compareWithin(VaultItem a, VaultItem b) {
    switch (sort) {
      case NotesSort.updatedDesc:
        final c = b.updatedAtOrImportedMs.compareTo(a.updatedAtOrImportedMs);
        return c != 0 ? c : a.id.compareTo(b.id);
      case NotesSort.createdDesc:
        final c = b.importedAtMs.compareTo(a.importedAtMs);
        return c != 0 ? c : a.id.compareTo(b.id);
      case NotesSort.titleAsc:
        final c = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        return c != 0 ? c : a.id.compareTo(b.id);
    }
  }

  out.sort((a, b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    return compareWithin(a, b);
  });
  return out;
}

int _compareNames(VaultItem a, VaultItem b) {
  final c = a.title.toLowerCase().compareTo(b.title.toLowerCase());
  return c != 0 ? c : a.title.compareTo(b.title);
}
