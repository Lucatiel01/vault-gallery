import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/models.dart';
import '../widgets/album_picker.dart';
import '../widgets/common.dart';
import 'notes_screens.dart';
import 'viewer_screen.dart';

class FavoritesTab extends ConsumerStatefulWidget {
  const FavoritesTab({super.key});

  @override
  ConsumerState<FavoritesTab> createState() => _FavoritesTabState();
}

class _FavoritesTabState extends ConsumerState<FavoritesTab> {
  bool _selecting = false;
  final Set<String> _selected = {};

  void _enterSelection(String id) {
    selectionHaptic();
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

  void _toggleSelectAll(List<VaultItem> favorites) {
    final ids = favorites.map((m) => m.id).toSet();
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

  @override
  Widget build(BuildContext context) {
    final itemsAsync = ref.watch(activeItemsProvider);
    final favorites =
        (itemsAsync.valueOrNull ?? const <VaultItem>[])
            .where((i) => i.isFavorite)
            .toList()
          ..sort((a, b) => b.sortTimeMs.compareTo(a.sortTimeMs));
    final favIds = favorites.map((m) => m.id).toSet();
    final effectiveSelected = _selected.intersection(favIds);
    final selectedItems = favorites
        .where((m) => effectiveSelected.contains(m.id))
        .toList(growable: false);
    final selectedMedia = selectedItems
        .where((m) => m.kind != ItemKind.note)
        .toList(growable: false);
    final hasSelection = selectedItems.isNotEmpty;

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
                  totalCount: favorites.length,
                  onClose: _exitSelection,
                  onToggleSelectAll: () => _toggleSelectAll(favorites),
                )
                : AppBar(
                  title: const Text('Favorites'),
                  actions: [
                    if (favorites.isNotEmpty)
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
        bottomNavigationBar:
            _selecting
                ? SelectionBottomBar(
                  actions: [
                    SelectionAction(
                      icon: Icons.favorite_rounded,
                      label: 'Unfavorite',
                      onTap:
                          hasSelection
                              ? () => _bulkFavorite(selectedItems, false)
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
        body: itemsAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error:
              (_, __) => const EmptyState(
                icon: Icons.error_outline_rounded,
                title: 'Could not load favorites',
                message: 'Lock and unlock the vault to try again.',
              ),
          data: (_) {
            if (favorites.isEmpty) {
              return const EmptyState(
                icon: Icons.favorite_border_rounded,
                title: 'No favorites yet',
                message:
                    'Open a photo or video and tap the heart — or tap the '
                    'heart while editing a note — to keep it here for quick access.',
              );
            }
            final mediaFavorites = favorites
                .where((i) => i.kind != ItemKind.note)
                .toList(growable: false);
            return GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: galleryColumns(context),
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              itemCount: favorites.length,
              itemBuilder: (context, index) {
                final item = favorites[index];
                return MediaGridTile(
                  item: item,
                  heroTag: 'favorites-${item.id}',
                  selecting: _selecting,
                  selected: effectiveSelected.contains(item.id),
                  onTap: () {
                    if (_selecting) {
                      _toggle(item.id);
                    } else if (item.kind == ItemKind.note) {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => NoteEditorScreen(itemId: item.id),
                        ),
                      );
                    } else {
                      final mediaIndex = mediaFavorites.indexWhere(
                        (m) => m.id == item.id,
                      );
                      if (mediaIndex < 0) return;
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder:
                              (_) => ViewerScreen(
                                itemIds: mediaFavorites
                                    .map((m) => m.id)
                                    .toList(growable: false),
                                initialIndex: mediaIndex,
                                heroTagPrefix: 'favorites',
                              ),
                        ),
                      );
                    }
                  },
                  onLongPress: () {
                    if (_selecting) {
                      _toggle(item.id);
                    } else {
                      _enterSelection(item.id);
                    }
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }
}
