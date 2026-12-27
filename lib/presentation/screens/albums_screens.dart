import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/models.dart';
import '../widgets/album_picker.dart';
import '../widgets/common.dart';
import 'viewer_screen.dart';

Future<void> promptAndCreateAlbum(BuildContext context, WidgetRef ref) async {
  final name = await promptForAlbumName(context);
  if (name == null || !context.mounted) return;
  await ref.read(appControllerProvider.notifier).createAlbum(name);
}

class AlbumsTab extends ConsumerWidget {
  const AlbumsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albumsAsync = ref.watch(albumsProvider);
    final activeItems =
        ref.watch(activeItemsProvider).valueOrNull ?? const <VaultItem>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Albums'),
        actions: [
          IconButton(
            tooltip: 'Lock now',
            icon: const Icon(Icons.lock_outline_rounded),
            onPressed: () => ref.read(appControllerProvider.notifier).lock(),
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => promptAndCreateAlbum(context, ref),
        icon: const Icon(Icons.create_new_folder_outlined),
        label: const Text('New album'),
      ),
      body: albumsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error:
            (_, __) => const EmptyState(
              icon: Icons.error_outline_rounded,
              title: 'Could not load albums',
              message: 'Lock and unlock the vault to try again.',
            ),
        data: (albums) {
          if (albums.isEmpty) {
            return EmptyState(
              icon: Icons.collections_bookmark_outlined,
              title: 'No albums yet',
              message:
                  'Create albums to group photos and videos. Open any item '
                  'and tap the album button to add it.',
              action: FilledButton.icon(
                onPressed: () => promptAndCreateAlbum(context, ref),
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('New album'),
              ),
            );
          }
          return GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: albumColumns(context),
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.92,
            ),
            itemCount: albums.length,
            itemBuilder: (context, index) {
              final album = albums[index];
              VaultItem? cover;
              for (final item in activeItems) {
                if (item.id == album.coverItemId &&
                    item.kind != ItemKind.note) {
                  cover = item;
                  break;
                }
              }
              return _AlbumCard(
                album: album,
                cover: cover,
                onTap:
                    () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => AlbumDetailScreen(albumId: album.id),
                      ),
                    ),
                onLongPress: () => _showAlbumActions(context, ref, album),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _showAlbumActions(
    BuildContext context,
    WidgetRef ref,
    Album album,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: scheme.surfaceContainerHigh,
      showDragHandle: true,
      builder:
          (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Text('', style: TextStyle(fontSize: 1)),
                  title: Text(
                    album.name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: scheme.error,
                  ),
                  title: Text(
                    'Delete album',
                    style: TextStyle(color: scheme.error),
                  ),
                  subtitle: const Text('Items themselves are not deleted.'),
                  onTap: () => Navigator.pop(ctx, 'delete'),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
    );
    if (action != 'delete' || !context.mounted) return;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete album?',
      message:
          '“${album.name}” will be removed. The photos and videos inside '
          'it stay in your vault.',
      confirmLabel: 'Delete album',
      destructive: true,
    );
    if (!confirmed) return;
    await ref.read(appControllerProvider.notifier).deleteAlbum(album.id);
  }
}

class _AlbumCard extends StatelessWidget {
  final Album album;
  final VaultItem? cover;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _AlbumCard({
    required this.album,
    required this.cover,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (cover != null)
              ItemThumbnail(item: cover!)
            else
              Container(
                color: scheme.surfaceContainerHigh,
                alignment: Alignment.center,
                child: Icon(
                  Icons.folder_rounded,
                  size: 46,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 26, 12, 12),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xCC000000)],
                  ),
                ),
                child: Text(
                  album.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.25,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<String?> _promptAlbumRename(
  BuildContext context,
  String currentName,
) async {
  final controller = TextEditingController(text: currentName);
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<String>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          backgroundColor: scheme.surfaceContainerHigh,
          title: const Text('Rename album'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 60,
            decoration: const InputDecoration(
              labelText: 'Album name',
              counterText: '',
            ),
            onSubmitted:
                (v) => Navigator.pop(ctx, v.trim().isEmpty ? null : v.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
              ),
              onPressed: () {
                final name = controller.text.trim();
                Navigator.pop(ctx, name.isEmpty ? null : name);
              },
              child: const Text('Save'),
            ),
          ],
        ),
  );
  controller.dispose();
  return result;
}

class AlbumDetailScreen extends ConsumerStatefulWidget {
  final String albumId;

  const AlbumDetailScreen({super.key, required this.albumId});

  @override
  ConsumerState<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

class _AlbumDetailScreenState extends ConsumerState<AlbumDetailScreen> {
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

  void _toggleSelectAll(List<VaultItem> items) {
    final ids = items.map((m) => m.id).toSet();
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

  Future<void> _moveToAlbum(List<VaultItem> items) async {
    if (items.isEmpty) return;
    final target = await pickOrCreateAlbum(
      context,
      ref,
      title: 'Move to album',
      excludeAlbumId: widget.albumId,
    );
    if (target == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(appControllerProvider.notifier)
          .moveManyToAlbum(
            fromAlbumId: widget.albumId,
            toAlbumId: target.id,
            itemIds: items.map((e) => e.id),
          );
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not move items.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Moved ${items.length} item${items.length == 1 ? '' : 's'} to ${target.name}.',
        ),
      ),
    );
  }

  Future<void> _removeFromAlbum(List<VaultItem> items) async {
    if (items.isEmpty) return;
    final ids = items.map((e) => e.id).toList(growable: false);
    final count = items.length;
    final controller = ref.read(appControllerProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await controller.removeManyFromAlbum(widget.albumId, ids);
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not remove items.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Removed $count item${count == 1 ? '' : 's'} from the album.',
        ),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            controller.addManyToAlbum(widget.albumId, ids);
          },
        ),
      ),
    );
  }

  Future<void> _renameAlbum() async {
    final albums = ref.read(albumsProvider).valueOrNull ?? const <Album>[];
    String current = '';
    for (final a in albums) {
      if (a.id == widget.albumId) {
        current = a.name;
        break;
      }
    }
    final newName = await _promptAlbumRename(context, current);
    if (newName == null || newName == current || !mounted) return;
    try {
      await ref
          .read(appControllerProvider.notifier)
          .renameAlbum(widget.albumId, newName);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Album renamed.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not rename album.')),
        );
      }
    }
  }

  Future<void> _pickAlbumCover(List<VaultItem> media) async {
    if (media.isEmpty) return;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      showDragHandle: true,
      isScrollControlled: true,
      builder:
          (ctx) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                    child: Text(
                      'Choose album cover',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Flexible(
                    child: GridView.builder(
                      shrinkWrap: true,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: galleryColumns(ctx),
                        mainAxisSpacing: 6,
                        crossAxisSpacing: 6,
                      ),
                      itemCount: media.length,
                      itemBuilder: (ctx2, index) {
                        final item = media[index];
                        return GestureDetector(
                          onTap: () => Navigator.pop(ctx, item.id),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: ItemThumbnail(item: item),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
    );
    if (chosen == null || !mounted) return;
    try {
      await ref
          .read(appControllerProvider.notifier)
          .setAlbumCover(widget.albumId, chosen);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Album cover updated.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not update album cover.')),
        );
      }
    }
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

  Future<void> _deleteAlbum() async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete album?',
      message: 'The photos and videos inside it stay in your vault.',
      confirmLabel: 'Delete album',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(appControllerProvider.notifier).deleteAlbum(widget.albumId);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final albums = ref.watch(albumsProvider).valueOrNull ?? const <Album>[];
    Album? album;
    for (final a in albums) {
      if (a.id == widget.albumId) {
        album = a;
        break;
      }
    }
    final itemsAsync = ref.watch(albumItemsProvider(widget.albumId));
    final media = (itemsAsync.valueOrNull ?? const <VaultItem>[])
        .where((i) => i.kind != ItemKind.note && !i.isTrashed)
        .toList(growable: false);
    final selectedItems = media
        .where((m) => _selected.contains(m.id))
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
                  totalCount: media.length,
                  onClose: _exitSelection,
                  onToggleSelectAll: () => _toggleSelectAll(media),
                )
                : AppBar(
                  title: Text(album?.name ?? 'Album'),
                  actions: [
                    if (media.isNotEmpty)
                      IconButton(
                        tooltip: 'Select items',
                        icon: const Icon(Icons.checklist_rounded),
                        onPressed:
                            () => setState(() {
                              _selecting = true;
                              _selected.clear();
                            }),
                      ),
                    if (album != null)
                      PopupMenuButton<String>(
                        tooltip: 'Album options',
                        onSelected: (value) {
                          switch (value) {
                            case 'rename':
                              _renameAlbum();
                            case 'cover':
                              _pickAlbumCover(media);
                            case 'delete':
                              _deleteAlbum();
                          }
                        },
                        itemBuilder:
                            (_) => [
                              const PopupMenuItem(
                                value: 'rename',
                                child: Row(
                                  children: [
                                    Icon(Icons.edit_outlined, size: 20),
                                    SizedBox(width: 10),
                                    Text('Rename album'),
                                  ],
                                ),
                              ),
                              PopupMenuItem(
                                value: 'cover',
                                enabled: media.isNotEmpty,
                                child: const Row(
                                  children: [
                                    Icon(Icons.photo_outlined, size: 20),
                                    SizedBox(width: 10),
                                    Text('Choose cover'),
                                  ],
                                ),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.delete_outline_rounded,
                                      size: 20,
                                      color:
                                          Theme.of(context).colorScheme.error,
                                    ),
                                    const SizedBox(width: 10),
                                    const Text('Delete album'),
                                  ],
                                ),
                              ),
                            ],
                      ),
                  ],
                ),
        bottomNavigationBar:
            _selecting
                ? SelectionBottomBar(
                  actions: [
                    SelectionAction(
                      icon: Icons.drive_file_move_rounded,
                      label: 'Move to album',
                      onTap:
                          hasSelection
                              ? () => _moveToAlbum(selectedItems)
                              : null,
                    ),
                    SelectionAction(
                      icon: Icons.folder_off_outlined,
                      label: 'Remove',
                      onTap:
                          hasSelection
                              ? () => _removeFromAlbum(selectedItems)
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
                title: 'Could not load this album',
                message: 'Lock and unlock the vault to try again.',
              ),
          data: (_) {
            if (media.isEmpty) {
              return const EmptyState(
                icon: Icons.photo_outlined,
                title: 'This album is empty',
                message:
                    'Open a photo or video from the Timeline and tap the '
                    'album button to add it here.',
              );
            }
            return GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: galleryColumns(context),
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              itemCount: media.length,
              itemBuilder: (context, index) {
                final item = media[index];
                return MediaGridTile(
                  item: item,
                  heroTag: 'album-${widget.albumId}-${item.id}',
                  selecting: _selecting,
                  selected: _selected.contains(item.id),
                  onTap: () {
                    if (_selecting) {
                      _toggle(item.id);
                    } else {
                      final mediaIndex = media.indexWhere(
                        (m) => m.id == item.id,
                      );
                      if (mediaIndex < 0) return;
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder:
                              (_) => ViewerScreen(
                                itemIds: media
                                    .map((m) => m.id)
                                    .toList(growable: false),
                                initialIndex: mediaIndex,
                                heroTagPrefix: 'album-${widget.albumId}',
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
