import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/models.dart';
import '../widgets/common.dart';

class TrashScreen extends ConsumerStatefulWidget {
  const TrashScreen({super.key});

  @override
  ConsumerState<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends ConsumerState<TrashScreen> {
  bool _selecting = false;
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(appControllerProvider.notifier).purgeExpiredNow();
    });
  }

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
    final ids = items.map((e) => e.id).toSet();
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

  Future<void> _restoreMany(List<VaultItem> items) async {
    if (items.isEmpty) return;
    final count = items.length;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(appControllerProvider.notifier)
          .restoreManyFromTrash(items.map((e) => e.id));
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not restore items.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(content: Text('Restored $count item${count == 1 ? '' : 's'}.')),
    );
  }

  Future<void> _deleteMany(List<VaultItem> items) async {
    if (items.isEmpty) return;
    final count = items.length;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete $count item${count == 1 ? '' : 's'} permanently?',
      message: 'This cannot be undone.',
      confirmLabel: 'Delete now',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(appControllerProvider.notifier)
          .purgeManyNow(items.map((e) => e.id));
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not delete items.')),
        );
      }
      return;
    }
    if (!mounted) return;
    _exitSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Permanently deleted $count item${count == 1 ? '' : 's'}.',
        ),
      ),
    );
  }

  Future<void> _deleteNow(VaultItem item) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete permanently?',
      message:
          '“${item.title}” will be removed immediately. This cannot be undone.',
      confirmLabel: 'Delete now',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(appControllerProvider.notifier).purgeNow(item.id);
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not delete item.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trashAsync = ref.watch(trashItemsProvider);
    final nowMs = ref.read(appServicesProvider).clock().millisecondsSinceEpoch;
    final sorted =
        (trashAsync.valueOrNull ?? const <VaultItem>[]).toList()
          ..sort((a, b) => (b.trashedAtMs ?? 0).compareTo(a.trashedAtMs ?? 0));
    final selectedItems = sorted
        .where((i) => _selected.contains(i.id))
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
                  totalCount: sorted.length,
                  onClose: _exitSelection,
                  onToggleSelectAll: () => _toggleSelectAll(sorted),
                )
                : AppBar(
                  title: const Text('Trash'),
                  actions: [
                    if (sorted.isNotEmpty)
                      IconButton(
                        tooltip: 'Select items',
                        icon: const Icon(Icons.checklist_rounded),
                        onPressed:
                            () => setState(() {
                              _selecting = true;
                              _selected.clear();
                            }),
                      ),
                    const SizedBox(width: 4),
                  ],
                ),
        bottomNavigationBar:
            _selecting
                ? SelectionBottomBar(
                  actions: [
                    SelectionAction(
                      icon: Icons.restore_rounded,
                      label: 'Restore',
                      onTap:
                          hasSelection
                              ? () => _restoreMany(selectedItems)
                              : null,
                    ),
                    SelectionAction(
                      icon: Icons.delete_forever_rounded,
                      label: 'Delete now',
                      destructive: true,
                      onTap:
                          hasSelection
                              ? () => _deleteMany(selectedItems)
                              : null,
                    ),
                  ],
                )
                : null,
        body: Column(
          children: [
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 17,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Items are kept for 30 days, then permanently deleted. '
                      'You can restore them any time before that.',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: trashAsync.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error:
                    (_, __) => const EmptyState(
                      icon: Icons.error_outline_rounded,
                      title: 'Could not load Trash',
                      message: 'Lock and unlock the vault to try again.',
                    ),
                data: (_) {
                  if (sorted.isEmpty) {
                    return const EmptyState(
                      icon: Icons.delete_outline_rounded,
                      title: 'Trash is empty',
                      message:
                          'Photos, videos, and notes you delete appear '
                          'here for 30 days before being removed for good.',
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                    itemCount: sorted.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final item = sorted[index];
                      final trashedAt = item.trashedAtMs ?? nowMs;
                      final ageDays =
                          ((nowMs - trashedAt) / Duration.millisecondsPerDay)
                              .floor();
                      final daysLeft = (30 - ageDays).clamp(0, 30);
                      final label =
                          daysLeft <= 0
                              ? 'Deletes on next cleanup'
                              : '$daysLeft day${daysLeft == 1 ? '' : 's'} left';
                      final selected = _selected.contains(item.id);
                      return Semantics(
                        label: item.title,
                        button: true,
                        selected: selected,
                        child: Material(
                          color:
                              selected
                                  ? scheme.primary.withValues(alpha: 0.12)
                                  : scheme.surfaceContainerLow,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color:
                                  selected
                                      ? scheme.primary
                                      : Colors.transparent,
                              width: 1.8,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: _selecting ? () => _toggle(item.id) : null,
                            onLongPress:
                                _selecting
                                    ? () => _toggle(item.id)
                                    : () => _enterSelection(item.id),
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Row(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: SizedBox(
                                      width: 54,
                                      height: 54,
                                      child: ItemThumbnail(item: item),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          '$label · ${formatBytes(item.sizeBytes)}',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color:
                                                daysLeft <= 3
                                                    ? scheme.secondary
                                                    : scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (_selecting)
                                    Icon(
                                      selected
                                          ? Icons.check_circle_rounded
                                          : Icons
                                              .radio_button_unchecked_rounded,
                                      color:
                                          selected
                                              ? scheme.primary
                                              : scheme.onSurfaceVariant,
                                      size: 24,
                                    )
                                  else ...[
                                    IconButton(
                                      tooltip: 'Restore',
                                      icon: const Icon(Icons.restore_rounded),
                                      onPressed: () async {
                                        await ref
                                            .read(
                                              appControllerProvider.notifier,
                                            )
                                            .restoreFromTrash(item.id);
                                      },
                                    ),
                                    IconButton(
                                      tooltip: 'Delete now',
                                      icon: Icon(
                                        Icons.delete_forever_rounded,
                                        color: scheme.error,
                                      ),
                                      onPressed: () => _deleteNow(item),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
