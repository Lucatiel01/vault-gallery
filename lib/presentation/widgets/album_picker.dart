import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/models.dart';
import 'common.dart';

/// Lets the user pick an existing album (optionally excluding one) or create a
/// new album on the spot. Returns the chosen album's id + name, or null when
/// cancelled.
Future<({String id, String name})?> pickOrCreateAlbum(
  BuildContext context,
  WidgetRef ref, {
  String title = 'Add to album',
  String? excludeAlbumId,
}) async {
  final session = ref.read(sessionProvider);
  if (session == null) return null;

  List<Album> albums;
  try {
    albums = await session.repository.listAlbums();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Could not load albums.')));
    }
    return null;
  }
  if (!context.mounted) return null;

  final available = albums
      .where((a) => a.id != excludeAlbumId)
      .toList(growable: false);
  const newAlbumValue = '__new_album__';
  final scheme = Theme.of(context).colorScheme;

  final choice = await showModalBottomSheet<String>(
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
                    const Icon(Icons.collections_bookmark_rounded, size: 20),
                    const SizedBox(width: 10),
                    Text(
                      title,
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if (available.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                        child: Text(
                          'No albums yet — create one below.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    for (final album in available)
                      ListTile(
                        leading: const Icon(Icons.folder_rounded),
                        title: Text(album.name),
                        onTap: () => Navigator.pop(ctx, album.id),
                      ),
                    ListTile(
                      leading: const Icon(Icons.add_rounded),
                      title: const Text('New album…'),
                      onTap: () => Navigator.pop(ctx, newAlbumValue),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ],
          ),
        ),
  );
  if (choice == null || !context.mounted) return null;

  if (choice == newAlbumValue) {
    final name = await promptForAlbumName(context);
    if (name == null || !context.mounted) return null;
    final created = await ref
        .read(appControllerProvider.notifier)
        .createAlbum(name);
    if (created == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not create album.')),
        );
      }
      return null;
    }
    return (id: created.id, name: created.name);
  }

  String? name;
  for (final album in available) {
    if (album.id == choice) {
      name = album.name;
      break;
    }
  }
  return (id: choice, name: name ?? 'album');
}
