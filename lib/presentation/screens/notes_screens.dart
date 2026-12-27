import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/gallery_query.dart';
import '../../domain/models.dart';
import '../widgets/common.dart';
import '../widgets/export_item_action.dart';

class NotesTab extends ConsumerStatefulWidget {
  const NotesTab({super.key});

  @override
  ConsumerState<NotesTab> createState() => _NotesTabState();
}

class _NotesTabState extends ConsumerState<NotesTab> {
  bool _selecting = false;
  final Set<String> _selected = {};

  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _searchBodies = false;
  NotesSort _sort = NotesSort.updatedDesc;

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
      final raw = await session.repository.getSetting('notes_sort');
      final sort = NotesSort.fromSetting(raw);
      if (mounted && sort != _sort) setState(() => _sort = sort);
    } catch (_) {
      // Keep default sort.
    }
  }

  Future<void> _setSort(NotesSort sort) async {
    setState(() => _sort = sort);
    try {
      await ref
          .read(sessionProvider)
          ?.repository
          .setSetting('notes_sort', sort.settingValue);
    } catch (_) {}
  }

  Future<void> _pickSort() async {
    final scheme = Theme.of(context).colorScheme;
    final chosen = await showModalBottomSheet<NotesSort>(
      context: context,
      backgroundColor: scheme.surfaceContainerHigh,
      showDragHandle: true,
      builder:
          (ctx) => SafeArea(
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
                        'Sort notes',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final sort in NotesSort.values)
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
    );
    if (chosen == null || chosen == _sort) return;
    await _setSort(chosen);
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _query = '';
      _searchBodies = false;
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

  void _toggleSelectAll(List<VaultItem> notes) {
    final ids = notes.map((n) => n.id).toSet();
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

  Future<void> _bulkTrash(List<VaultItem> notes) async {
    if (notes.isEmpty) return;
    final count = notes.length;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Move $count note${count == 1 ? '' : 's'} to trash?',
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
          .moveManyToTrash(notes.map((e) => e.id));
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not move notes to trash.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text('Moved $count note${count == 1 ? '' : 's'} to trash.'),
      ),
    );
  }

  void _openEditor(BuildContext context, String? itemId) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => NoteEditorScreen(itemId: itemId)));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final itemsAsync = ref.watch(activeItemsProvider);
    final allNotes = (itemsAsync.valueOrNull ?? const <VaultItem>[])
        .where((i) => i.kind == ItemKind.note)
        .toList(growable: false);

    final trimmed = _query.trim();
    final q = trimmed.toLowerCase();
    final wantBody = _searchBodies && q.isNotEmpty;
    var bodyMatches = const <String>{};
    var searchingBodies = false;
    if (wantBody) {
      final matchesAsync = ref.watch(noteBodySearchProvider(trimmed));
      bodyMatches = matchesAsync.valueOrNull ?? const <String>{};
      searchingBodies = matchesAsync.isLoading;
    }

    final filtered = allNotes
        .where((note) {
          if (q.isEmpty) return true;
          if (note.title.toLowerCase().contains(q)) return true;
          return wantBody &&
              note.kind == ItemKind.note &&
              bodyMatches.contains(note.id);
        })
        .toList(growable: false);
    final notes = sortNotes(filtered, _sort);
    final visibleIds = notes.map((n) => n.id).toSet();
    final effectiveSelected = _selected.intersection(visibleIds);
    final selectedNotes = notes
        .where((n) => effectiveSelected.contains(n.id))
        .toList(growable: false);
    final hasSelection = selectedNotes.isNotEmpty;
    final hasAnyNotes = allNotes.isNotEmpty;

    final Widget content;
    if (itemsAsync.isLoading && !itemsAsync.hasValue) {
      content = const Center(child: CircularProgressIndicator());
    } else if (itemsAsync.hasError && !itemsAsync.hasValue) {
      content = const EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Could not load notes',
        message: 'Lock and unlock the vault to try again.',
      );
    } else if (!hasAnyNotes) {
      content = EmptyState(
        icon: Icons.sticky_note_2_outlined,
        title: 'No notes yet',
        message:
            'Write private notes. Titles and note text are stored '
            'encrypted inside this vault.',
        action: FilledButton.icon(
          onPressed: () => _openEditor(context, null),
          icon: const Icon(Icons.add_rounded, size: 20),
          label: const Text('Write a note'),
        ),
      );
    } else if (notes.isEmpty) {
      content = EmptyState(
        icon: Icons.search_off_rounded,
        title: 'No notes match',
        message:
            q.isEmpty
                ? 'No notes match the current view.'
                : 'No notes match your search.',
        action: OutlinedButton.icon(
          onPressed: _clearSearch,
          icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
          label: const Text('Clear search'),
        ),
      );
    } else {
      content = ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        itemCount: notes.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final note = notes[index];
          return _NoteCard(
            note: note,
            selecting: _selecting,
            selected: effectiveSelected.contains(note.id),
            onTap: () {
              if (_selecting) {
                _toggle(note.id);
              } else {
                _openEditor(context, note.id);
              }
            },
            onLongPress: () {
              if (_selecting) {
                _toggle(note.id);
              } else {
                _enterSelection(note.id);
              }
            },
          );
        },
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
                  selectedCount: selectedNotes.length,
                  totalCount: notes.length,
                  onClose: _exitSelection,
                  onToggleSelectAll: () => _toggleSelectAll(notes),
                )
                : AppBar(
                  title: const Text('Notes'),
                  actions: [
                    if (notes.isNotEmpty)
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
                    const SizedBox(width: 4),
                  ],
                ),
        floatingActionButton:
            _selecting
                ? null
                : FloatingActionButton.extended(
                  onPressed: () => _openEditor(context, null),
                  icon: const Icon(Icons.edit_note_rounded),
                  label: const Text('New note'),
                ),
        bottomNavigationBar:
            _selecting
                ? SelectionBottomBar(
                  actions: [
                    SelectionAction(
                      icon: Icons.delete_outline_rounded,
                      label: 'Move to trash',
                      destructive: true,
                      onTap:
                          hasSelection ? () => _bulkTrash(selectedNotes) : null,
                    ),
                  ],
                )
                : null,
        body: Column(
          children: [
            if (!_selecting && hasAnyNotes)
              _buildSearchBar(scheme, searchingBodies: searchingBodies),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar(ColorScheme scheme, {required bool searchingBodies}) {
    final showBodyToggle = _query.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
          child: TextField(
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
            textInputAction: TextInputAction.search,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              hintText: 'Search notes',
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
                        onPressed:
                            () => setState(() {
                              _searchController.clear();
                              _query = '';
                            }),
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
                tooltip: 'Sort notes',
              ),
              if (showBodyToggle) ...[
                const SizedBox(width: 6),
                FilterChip(
                  label: const Text('Note text'),
                  selected: _searchBodies,
                  onSelected: (value) => setState(() => _searchBodies = value),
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
        const SizedBox(height: 4),
      ],
    );
  }
}

class _NoteCard extends StatelessWidget {
  final VaultItem note;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _NoteCard({
    required this.note,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: note.title,
      button: true,
      selected: selected,
      child: Material(
        color:
            selected
                ? scheme.primary.withValues(alpha: 0.12)
                : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected ? scheme.primary : Colors.transparent,
            width: 1.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.notes_rounded,
                    color: scheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        note.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${note.updatedAtMs != null && note.updatedAtMs != note.importedAtMs ? 'Updated' : 'Created'} ${formatShortDate(note.updatedAtOrImportedMs)} · ${formatBytes(note.sizeBytes)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (note.pinned) ...[
                  Icon(
                    Icons.push_pin_rounded,
                    size: 17,
                    color: scheme.secondary,
                  ),
                  const SizedBox(width: 8),
                ],
                if (selecting)
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                    size: 24,
                  )
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class NoteEditorScreen extends ConsumerStatefulWidget {
  final String? itemId;

  const NoteEditorScreen({super.key, this.itemId});

  @override
  ConsumerState<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends ConsumerState<NoteEditorScreen> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _bodyController = TextEditingController();
  VaultItem? _item;
  bool _loading = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.itemId != null) {
      _loading = true;
      _load();
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final session = ref.read(sessionProvider);
    final id = widget.itemId;
    if (session == null || id == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      final item = await session.repository.getItem(id);
      if (item == null || item.kind != ItemKind.note) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = 'This note is no longer available.';
          });
        }
        return;
      }
      final body = await ref
          .read(appControllerProvider.notifier)
          .readNoteBody(item);
      if (!mounted) return;
      _titleController.text = item.title == 'Untitled note' ? '' : item.title;
      _bodyController.text = body;
      setState(() {
        _item = item;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not open this note.';
      });
    }
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final saved = await ref
        .read(appControllerProvider.notifier)
        .saveNote(
          existing: _item,
          title: _titleController.text,
          body: _bodyController.text,
        );
    if (!mounted) return;
    if (saved == null) {
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Could not save the note.')));
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _togglePinned() async {
    final item = _item;
    if (item == null) return;
    final controller = ref.read(appControllerProvider.notifier);
    try {
      await controller.setNotePinned(item, !item.pinned);
      if (mounted) {
        setState(() => _item = item.copyWith(pinned: !item.pinned));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Could not update pin.')));
      }
    }
  }

  Future<void> _toggleFavorite() async {
    final item = _item;
    if (item == null) return;
    final controller = ref.read(appControllerProvider.notifier);
    try {
      await controller.toggleFavorite(item);
      if (mounted) {
        setState(() => _item = item.copyWith(isFavorite: !item.isFavorite));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not update favorite.')),
        );
      }
    }
  }

  Future<void> _exportNote() async {
    final item = _item;
    if (item == null) return;
    await exportDecryptedItemFlow(context, ref, item);
  }

  Future<void> _moveToTrash() async {
    final item = _item;
    if (item == null || _saving) return;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Move note to trash?',
      message: 'It will be kept for 30 days and then permanently deleted.',
      confirmLabel: 'Move to trash',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(appControllerProvider.notifier).moveToTrash(item.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final borderNone = InputDecoration(
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      disabledBorder: InputBorder.none,
      contentPadding: EdgeInsets.zero,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(_item == null ? 'New note' : 'Edit note'),
        actions: [
          if (_item != null)
            IconButton(
              tooltip: _item!.pinned ? 'Unpin note' : 'Pin note',
              icon: Icon(
                _item!.pinned
                    ? Icons.push_pin_rounded
                    : Icons.push_pin_outlined,
                color:
                    _item!.pinned
                        ? Theme.of(context).colorScheme.secondary
                        : null,
              ),
              onPressed: _saving ? null : _togglePinned,
            ),
          if (_item != null)
            IconButton(
              tooltip:
                  _item!.isFavorite
                      ? 'Remove from favorites'
                      : 'Add to favorites',
              icon: Icon(
                _item!.isFavorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                color: _item!.isFavorite ? const Color(0xFFF27E8A) : null,
              ),
              onPressed: _saving ? null : _toggleFavorite,
            ),
          if (_item != null)
            IconButton(
              tooltip: 'Move to trash',
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _saving ? null : _moveToTrash,
            ),
          if (_item != null)
            PopupMenuButton<String>(
              tooltip: 'More options',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (value) {
                if (value == 'export') _exportNote();
              },
              itemBuilder:
                  (_) => const [
                    PopupMenuItem(
                      value: 'export',
                      child: Row(
                        children: [
                          Icon(Icons.file_upload_outlined, size: 20),
                          SizedBox(width: 12),
                          Text('Export decrypted copy'),
                        ],
                      ),
                    ),
                  ],
            ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton(
              onPressed: (_saving || _loading || _error != null) ? null : _save,
              child:
                  _saving
                      ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                      : const Text(
                        'Save',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
            ),
          ),
        ],
      ),
      body:
          _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? EmptyState(
                icon: Icons.sticky_note_2_outlined,
                title: 'Note unavailable',
                message: _error!,
              )
              : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _titleController,
                        enabled: !_saving,
                        maxLines: 2,
                        minLines: 1,
                        textCapitalization: TextCapitalization.sentences,
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: scheme.onSurface,
                        ),
                        decoration: borderNone.copyWith(
                          hintText: 'Title',
                          hintStyle: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.5,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Divider(),
                      Expanded(
                        child: TextField(
                          controller: _bodyController,
                          enabled: !_saving,
                          maxLines: null,
                          expands: true,
                          textAlignVertical: TextAlignVertical.top,
                          keyboardType: TextInputType.multiline,
                          textCapitalization: TextCapitalization.sentences,
                          style: const TextStyle(fontSize: 15.5, height: 1.55),
                          decoration: borderNone.copyWith(
                            hintText: 'Write somethingâ€¦',
                            contentPadding: const EdgeInsets.only(
                              top: 16,
                              bottom: 16,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
    );
  }
}
