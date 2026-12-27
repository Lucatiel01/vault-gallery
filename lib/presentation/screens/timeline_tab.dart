import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../app/providers.dart';
import '../../domain/gallery_query.dart';
import '../../domain/models.dart';
import '../widgets/album_picker.dart';
import '../widgets/common.dart';
import 'import_picker_screen.dart';
import 'notes_screens.dart';
import 'trash_screen.dart';
import 'viewer_screen.dart';

class TimelineTab extends ConsumerStatefulWidget {
  const TimelineTab({super.key});

  @override
  ConsumerState<TimelineTab> createState() => _TimelineTabState();
}

class _TimelineTabState extends ConsumerState<TimelineTab> {
  static const int _pageSize = 60;

  bool _selecting = false;
  final Set<String> _selected = {};

  // Search / filter / sort state.
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  Set<ItemKind> _kinds = {ItemKind.photo, ItemKind.video};
  bool _favoritesOnly = false;
  bool _searchNoteBodies = false;
  DateTimeRange? _dateRange;
  GallerySort _sort = GallerySort.takenNewest;

  // Paginated feed state.
  List<VaultItem> _items = const [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  Object? _loadError;
  int _requestToken = 0;
  String? _lastSignature;
  GalleryQuery? _activeQuery;
  GallerySort? _activeSort;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    final session = ref.read(sessionProvider);
    if (session == null) return;
    try {
      final raw = await session.repository.getSetting('timeline_sort');
      final sort = GallerySort.fromSetting(raw);
      if (mounted && sort != _sort) setState(() => _sort = sort);
    } catch (_) {
      // Keep the default sort if the setting can't be read.
    }
  }

  Future<void> _setSort(GallerySort sort) async {
    setState(() => _sort = sort);
    try {
      await ref
          .read(sessionProvider)
          ?.repository
          .setSetting('timeline_sort', sort.settingValue);
    } catch (_) {
      // Persisting the preference is best-effort.
    }
  }

  String _signatureOf(GalleryQuery query, GallerySort sort) {
    final bodyIds = query.matchedNoteBodyIds.toList()..sort();
    return [
      sort.settingValue,
      query.kinds.map((k) => k.name).join(','),
      query.favoritesOnly,
      query.startMs,
      query.endMs,
      query.query.trim().toLowerCase(),
      query.searchNoteBodies,
      bodyIds.join(','),
    ].join('|');
  }

  Future<void> _reload() async {
    final session = ref.read(sessionProvider);
    final query = _activeQuery;
    final sort = _activeSort;
    final token = ++_requestToken;
    if (session == null || query == null || sort == null) return;
    if (mounted) {
      setState(() {
        _loading = true;
        _loadingMore = false;
        _loadError = null;
      });
    }
    try {
      final page = await session.repository.queryActiveItems(
        kinds: query.kinds,
        favoritesOnly: query.favoritesOnly,
        startMs: query.startMs,
        endMs: query.endMs,
        queryText: query.query,
        searchNoteBodies: query.searchNoteBodies,
        matchedNoteBodyIds: query.matchedNoteBodyIds,
        sort: sort,
        limit: _pageSize,
        offset: 0,
      );
      if (!mounted || token != _requestToken) return;
      setState(() {
        _items = page;
        _loading = false;
        _hasMore = page.length == _pageSize;
      });
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _loading = false;
        _items = const [];
        _hasMore = false;
        _loadError = e;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final session = ref.read(sessionProvider);
    final query = _activeQuery;
    final sort = _activeSort;
    if (session == null || query == null || sort == null) return;
    final token = _requestToken;
    setState(() => _loadingMore = true);
    try {
      final page = await session.repository.queryActiveItems(
        kinds: query.kinds,
        favoritesOnly: query.favoritesOnly,
        startMs: query.startMs,
        endMs: query.endMs,
        queryText: query.query,
        searchNoteBodies: query.searchNoteBodies,
        matchedNoteBodyIds: query.matchedNoteBodyIds,
        sort: sort,
        limit: _pageSize,
        offset: _items.length,
      );
      if (!mounted || token != _requestToken) return;
      setState(() {
        _items = [..._items, ...page];
        _loadingMore = false;
        _hasMore = page.length == _pageSize;
      });
    } catch (_) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _loadingMore = false;
        _hasMore = false;
      });
    }
  }

  ({int startMs, int endMs})? get _dateBounds {
    final range = _dateRange;
    if (range == null) return null;
    final start = DateTime(
      range.start.year,
      range.start.month,
      range.start.day,
    );
    final end = DateTime(
      range.end.year,
      range.end.month,
      range.end.day,
      23,
      59,
      59,
      999,
    );
    return (
      startMs: start.millisecondsSinceEpoch,
      endMs: end.millisecondsSinceEpoch,
    );
  }

  void _clearQuery() {
    _searchController.clear();
    setState(() => _query = '');
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _kinds = {ItemKind.photo, ItemKind.video};
      _favoritesOnly = false;
      _searchNoteBodies = false;
      _dateRange = null;
    });
  }

  void _enterSelection(String id) {
    selectionHaptic();
    FocusScope.of(context).unfocus();
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(id);
    });
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggle(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _toggleSelectAll() {
    final ids = _items.map((m) => m.id).toSet();
    setState(() {
      if (ids.isNotEmpty && _selected.containsAll(ids)) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(ids);
      }
    });
  }

  Future<void> _pickSort() async {
    final scheme = Theme.of(context).colorScheme;
    final chosen = await showModalBottomSheet<GallerySort>(
      context: context,
      backgroundColor: scheme.surfaceContainerHigh,
      showDragHandle: true,
      isScrollControlled: true,
      builder:
          (ctx) => SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Row(
                      children: [
                        const Icon(Icons.swap_vert_rounded, size: 20),
                        const SizedBox(width: 10),
                        Text(
                          'Sort by',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  for (final sort in GallerySort.values)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        sort == _sort
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_off_rounded,
                        color:
                            sort == _sort
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                        size: 22,
                      ),
                      title: Text(sort.label),
                      onTap: () => Navigator.pop(ctx, sort),
                    ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
    );
    if (chosen == null || chosen == _sort) return;
    await _setSort(chosen);
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1990, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _dateRange,
      helpText: 'Filter by date',
    );
    if (picked == null || !mounted) return;
    setState(() => _dateRange = picked);
  }

  String _dateLabel() {
    final range = _dateRange;
    if (range == null) return 'Date';
    final full = DateFormat('MMM d, y');
    final sameDay =
        range.start.year == range.end.year &&
        range.start.month == range.end.month &&
        range.start.day == range.end.day;
    if (sameDay) return full.format(range.start);
    return '${DateFormat('MMM d').format(range.start)} – ${full.format(range.end)}';
  }

  Future<void> _bulkFavorite(List<VaultItem> items, bool value) async {
    if (items.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(appControllerProvider.notifier)
          .setFavoriteMany(items.map((e) => e.id), value);
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not update favorites.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          value
              ? 'Added ${items.length} item${items.length == 1 ? '' : 's'} to favorites.'
              : 'Removed ${items.length} item${items.length == 1 ? '' : 's'} from favorites.',
        ),
      ),
    );
  }

  Future<void> _bulkAddToAlbum(List<VaultItem> items) async {
    if (items.isEmpty) return;
    final target = await pickOrCreateAlbum(context, ref);
    if (target == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(appControllerProvider.notifier)
          .addManyToAlbum(target.id, items.map((e) => e.id));
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not add items to the album.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Added ${items.length} item${items.length == 1 ? '' : 's'} to ${target.name}.',
        ),
      ),
    );
  }

  Future<void> _bulkTrash(List<VaultItem> items) async {
    if (items.isEmpty) return;
    final count = items.length;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Move $count item${count == 1 ? '' : 's'} to trash?',
      message:
          'They will be kept for 30 days and then permanently deleted. '
          'You can restore them from Trash before then.',
      confirmLabel: 'Move to trash',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(appControllerProvider.notifier)
          .moveManyToTrash(items.map((e) => e.id));
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not move items to trash.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text('Moved $count item${count == 1 ? '' : 's'} to trash.'),
      ),
    );
  }

  void _onItemTap(VaultItem item) {
    if (_selecting) {
      _toggle(item.id);
      return;
    }
    if (item.kind == ItemKind.note) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => NoteEditorScreen(itemId: item.id)),
      );
      return;
    }
    final media = _items
        .where((i) => i.kind != ItemKind.note)
        .toList(growable: false);
    final index = media.indexWhere((i) => i.id == item.id);
    if (index < 0) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder:
            (_) => ViewerScreen(
              itemIds: media.map((i) => i.id).toList(growable: false),
              initialIndex: index,
              heroTagPrefix: 'timeline',
            ),
      ),
    );
  }

  void _onItemLongPress(VaultItem item) {
    if (_selecting) {
      _toggle(item.id);
    } else {
      _enterSelection(item.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // Reload the feed whenever vault contents change (bulk actions, viewer
    // edits, imports, restore...).
    ref.listen<int>(dataVersionProvider, (_, __) {
      _reload();
    });

    final trimmedQuery = _query.trim();
    final wantBodySearch =
        _searchNoteBodies &&
        trimmedQuery.isNotEmpty &&
        _kinds.contains(ItemKind.note);
    var bodyMatches = const <String>{};
    var searchingBodies = false;
    if (wantBodySearch) {
      final matchesAsync = ref.watch(noteBodySearchProvider(trimmedQuery));
      bodyMatches = matchesAsync.valueOrNull ?? const <String>{};
      searchingBodies = matchesAsync.isLoading;
    }

    final bounds = _dateBounds;
    final query = GalleryQuery(
      kinds: _kinds,
      favoritesOnly: _favoritesOnly,
      startMs: bounds?.startMs,
      endMs: bounds?.endMs,
      query: _query,
      searchNoteBodies: _searchNoteBodies,
      matchedNoteBodyIds: bodyMatches,
    );

    final signature = _signatureOf(query, _sort);
    if (signature != _lastSignature) {
      _lastSignature = signature;
      _activeQuery = query;
      _activeSort = _sort;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reload();
      });
    }

    final effectiveSelected =
        _selected.where((id) => _items.any((m) => m.id == id)).toSet();
    final selectedItems = _items
        .where((m) => effectiveSelected.contains(m.id))
        .toList(growable: false);
    final selectedMedia = selectedItems
        .where((m) => m.kind != ItemKind.note)
        .toList(growable: false);
    final allFavorite =
        selectedItems.isNotEmpty && selectedItems.every((i) => i.isFavorite);
    final hasSelection = selectedItems.isNotEmpty;

    final Widget content;
    if (_loading && _items.isEmpty) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_loadError != null) {
      content = const EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Could not load the timeline',
        message: 'Lock and unlock the vault to try again.',
      );
    } else if (_items.isEmpty) {
      if (query.isActive) {
        content = EmptyState(
          icon: Icons.search_off_rounded,
          title: 'No matches',
          message: 'No items match your search and filters.',
          action: OutlinedButton.icon(
            onPressed: _clearFilters,
            icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
            label: const Text('Clear filters'),
          ),
        );
      } else {
        content = EmptyState(
          icon: Icons.photo_library_outlined,
          title: 'No photos or videos yet',
          message:
              'Import photos and videos from your device. Copies are '
              'encrypted and verified before originals are deleted. '
              'Text notes live in the Notes tab.',
          action: FilledButton.icon(
            onPressed:
                () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ImportPickerScreen()),
                ),
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 19),
            label: const Text('Import from device'),
          ),
        );
      }
    } else {
      content = NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical &&
              notification.metrics.pixels >
                  notification.metrics.maxScrollExtent - 700) {
            _loadMore();
          }
          return false;
        },
        child: _TimelineContent(
          sorted: _items,
          sort: _sort,
          selecting: _selecting,
          selectedIds: effectiveSelected,
          loadingMore: _loadingMore,
          onItemTap: _onItemTap,
          onItemLongPress: _onItemLongPress,
        ),
      );
    }

    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting) _exitSelection();
      },
      child: Scaffold(
        appBar:
            _selecting
                ? SelectionAppBar(
                  selectedCount: selectedItems.length,
                  totalCount: _items.length,
                  onClose: _exitSelection,
                  onToggleSelectAll: _toggleSelectAll,
                )
                : AppBar(
                  title: const Text('Timeline'),
                  actions: [
                    if (_items.isNotEmpty)
                      IconButton(
                        tooltip: 'Select items',
                        icon: const Icon(Icons.checklist_rounded),
                        onPressed:
                            () => setState(() {
                              _selecting = true;
                              _selected.clear();
                            }),
                      ),
                    IconButton(
                      tooltip: 'Lock now',
                      icon: const Icon(Icons.lock_outline_rounded),
                      onPressed:
                          () => ref.read(appControllerProvider.notifier).lock(),
                    ),
                    IconButton(
                      tooltip: 'Trash',
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed:
                          () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const TrashScreen(),
                            ),
                          ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
        floatingActionButton:
            _selecting
                ? null
                : FloatingActionButton.extended(
                  onPressed:
                      () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const ImportPickerScreen(),
                        ),
                      ),
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Import'),
                ),
        bottomNavigationBar:
            _selecting
                ? SelectionBottomBar(
                  actions: [
                    SelectionAction(
                      icon:
                          allFavorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                      label: allFavorite ? 'Unfavorite' : 'Favorite',
                      onTap:
                          hasSelection
                              ? () => _bulkFavorite(selectedItems, !allFavorite)
                              : null,
                    ),
                    SelectionAction(
                      icon: Icons.collections_bookmark_outlined,
                      label: 'Add to album',
                      onTap:
                          selectedMedia.isNotEmpty
                              ? () => _bulkAddToAlbum(selectedMedia)
                              : null,
                    ),
                    SelectionAction(
                      icon: Icons.delete_outline_rounded,
                      label: 'Move to trash',
                      destructive: true,
                      onTap:
                          hasSelection ? () => _bulkTrash(selectedItems) : null,
                    ),
                  ],
                )
                : null,
        body: Column(
          children: [
            if (!_selecting)
              _buildFilterBar(scheme, searchingBodies: searchingBodies),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(ColorScheme scheme, {required bool searchingBodies}) {
    final showNoteTextToggle =
        _query.trim().isNotEmpty && _kinds.contains(ItemKind.note);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: TextField(
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
            textInputAction: TextInputAction.search,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              hintText: 'Search titles',
              prefixIcon: const Icon(Icons.search_rounded, size: 21),
              suffixIcon:
                  searchingBodies
                      ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                      : _query.isEmpty
                      ? null
                      : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: _clearQuery,
                      ),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
              fillColor: scheme.surfaceContainerLow,
            ),
          ),
        ),
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              ActionChip(
                avatar: const Icon(Icons.swap_vert_rounded, size: 17),
                label: Text(_sort.label),
                onPressed: _pickSort,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                tooltip: 'Sort',
              ),
              const SizedBox(width: 6),
              _kindChip(ItemKind.photo, 'Photos', Icons.photo_outlined),
              const SizedBox(width: 6),
              _kindChip(ItemKind.video, 'Videos', Icons.videocam_outlined),
              const SizedBox(width: 6),
              _kindChip(ItemKind.note, 'Notes', Icons.sticky_note_2_outlined),
              const SizedBox(width: 6),
              FilterChip(
                label: const Text('Favorites'),
                selected: _favoritesOnly,
                onSelected: (value) => setState(() => _favoritesOnly = value),
                showCheckmark: false,
                avatar: const Icon(Icons.favorite_border_rounded, size: 16),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              const SizedBox(width: 6),
              InputChip(
                label: Text(_dateLabel()),
                avatar:
                    _dateRange == null
                        ? const Icon(Icons.date_range_rounded, size: 16)
                        : null,
                onPressed: _pickDateRange,
                onDeleted:
                    _dateRange == null
                        ? null
                        : () => setState(() => _dateRange = null),
                deleteIcon: const Icon(Icons.close_rounded, size: 16),
                tooltip: 'Filter by date',
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              if (showNoteTextToggle) ...[
                const SizedBox(width: 6),
                FilterChip(
                  label: const Text('Note text'),
                  selected: _searchNoteBodies,
                  onSelected:
                      (value) => setState(() => _searchNoteBodies = value),
                  showCheckmark: false,
                  avatar: const Icon(Icons.notes_rounded, size: 16),
                  tooltip: 'Also search inside note text',
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
              const SizedBox(width: 4),
            ],
          ),
        ),
        const SizedBox(height: 6),
      ],
    );
  }

  Widget _kindChip(ItemKind kind, String label, IconData icon) {
    final selected = _kinds.contains(kind);
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (value) {
        setState(() {
          if (value) {
            _kinds.add(kind);
          } else {
            _kinds.remove(kind);
          }
        });
      },
      showCheckmark: false,
      avatar: Icon(icon, size: 16),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

class _DayGroup {
  final int dayMs;
  final List<VaultItem> items;

  _DayGroup(this.dayMs, this.items);
}

class _TimelineContent extends StatelessWidget {
  final List<VaultItem> sorted;
  final GallerySort sort;
  final bool selecting;
  final Set<String> selectedIds;
  final bool loadingMore;
  final void Function(VaultItem item) onItemTap;
  final void Function(VaultItem item) onItemLongPress;

  const _TimelineContent({
    required this.sorted,
    required this.sort,
    required this.selecting,
    required this.selectedIds,
    required this.loadingMore,
    required this.onItemTap,
    required this.onItemLongPress,
  });

  Widget _tile(VaultItem item) {
    return MediaGridTile(
      item: item,
      heroTag: 'timeline-${item.id}',
      selecting: selecting,
      selected: selectedIds.contains(item.id),
      onTap: () => onItemTap(item),
      onLongPress: () => onItemLongPress(item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final columns = galleryColumns(context);
    const footer = Center(
      child: Padding(
        padding: EdgeInsets.all(18),
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );

    if (!sort.groupedByDay) {
      return GridView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
        ),
        itemCount: sorted.length + (loadingMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= sorted.length) return footer;
          return _tile(sorted[index]);
        },
      );
    }

    final groups = <String, _DayGroup>{};
    for (final item in sorted) {
      final timeMs = sort.groupTimeMs(item);
      final key = dayKey(timeMs);
      groups.putIfAbsent(key, () => _DayGroup(timeMs, [])).items.add(item);
    }
    final ordered = groups.values.toList();
    final scheme = Theme.of(context).colorScheme;

    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        for (final group in ordered) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      formatDayHeader(group.dayMs),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ),
                  Text(
                    '${group.items.length}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, index) => _tile(group.items[index]),
                childCount: group.items.length,
              ),
            ),
          ),
        ],
        if (loadingMore) const SliverToBoxAdapter(child: footer),
        const SliverToBoxAdapter(child: SizedBox(height: 96)),
      ],
    );
  }
}
