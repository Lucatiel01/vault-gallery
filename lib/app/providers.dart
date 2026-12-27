import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/thumbnail_cache.dart';
import '../domain/biometric_service.dart';
import '../domain/models.dart';
import '../domain/storage_stats.dart';
import '../domain/vault_session.dart';
import 'app_controller.dart';
import 'app_services.dart';

/// Overridden in main() with the bootstrapped services.
final appServicesProvider = Provider<AppServices>((ref) {
  throw UnimplementedError('appServicesProvider must be overridden');
});

/// Bumped whenever vault contents/settings change so list providers reload.
final dataVersionProvider = StateProvider<int>((ref) => 0);

final appControllerProvider = StateNotifierProvider<AppController, AppState>((
  ref,
) {
  final controller = AppController(ref.watch(appServicesProvider), () {
    ref.read(dataVersionProvider.notifier).state++;
  });
  // Fire and forget; the UI shows a splash while state is AppBooting.
  controller.init();
  return controller;
});

final sessionProvider = Provider<VaultSession?>((ref) {
  final state = ref.watch(appControllerProvider);
  return state is AppUnlocked ? state.session : null;
});

final activeItemsProvider = FutureProvider<List<VaultItem>>((ref) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return const [];
  return session.repository.listActiveItems();
});

/// Decrypts note bodies on demand to find notes containing [query]. Watched
/// only while "Note text" search is enabled and a query is present.
final noteBodySearchProvider = FutureProvider.autoDispose
    .family<Set<String>, String>((ref, query) async {
      final q = query.trim().toLowerCase();
      ref.watch(dataVersionProvider);
      final session = ref.watch(sessionProvider);
      if (session == null || q.isEmpty) return const <String>{};
      final notes = await session.repository.listActiveNoteItems();
      if (notes.isEmpty) return const <String>{};
      final noteService = ref
          .read(appServicesProvider)
          .createNoteService(session);
      final matches = <String>{};
      for (final note in notes) {
        try {
          final body = await noteService.readNoteBody(note);
          if (body.toLowerCase().contains(q)) matches.add(note.id);
        } catch (_) {
          // Unreadable note: skip it rather than failing the whole search.
        }
      }
      return matches;
    });

final trashItemsProvider = FutureProvider<List<VaultItem>>((ref) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return const [];
  return session.repository.listTrashItems();
});

final albumsProvider = FutureProvider<List<Album>>((ref) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return const [];
  return session.repository.listAlbums();
});

final albumItemsProvider = FutureProvider.family<List<VaultItem>, String>((
  ref,
  albumId,
) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return const [];
  return session.repository.listAlbumItems(albumId);
});

/// Storage usage of the unlocked vault (originals, thumbnails, trash, DB, temp).
final storageStatsProvider = FutureProvider.autoDispose<StorageStats>((
  ref,
) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  const empty = StorageStats(
    originalsBytes: 0,
    thumbnailsBytes: 0,
    trashBytes: 0,
    databaseBytes: 0,
    tempBytes: 0,
  );
  if (session == null) return empty;
  final services = ref.read(appServicesProvider);
  return computeStorageStats(
    repository: session.repository,
    location: session.location,
    videoTempDir: services.videoTempDir,
  );
});

/// Timestamp of the last successful encrypted backup export, if any.
final backupStatusProvider =
    FutureProvider.autoDispose<({int? lastBackupAtMs})>((ref) async {
      ref.watch(dataVersionProvider);
      final session = ref.watch(sessionProvider);
      if (session == null) return (lastBackupAtMs: null);
      try {
        final raw = await session.repository.getSetting('last_backup_at_ms');
        return (lastBackupAtMs: int.tryParse(raw ?? ''));
      } catch (_) {
        return (lastBackupAtMs: null);
      }
    });

final lockGraceProvider = FutureProvider<int>((ref) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return 0;
  final raw = await session.repository.getSetting('lock_grace_seconds');
  final parsed = int.tryParse(raw ?? '') ?? 0;
  return parsed < 0 ? 0 : parsed;
});

/// Whether the currently unlocked vault has a biometric enrollment file.
final biometricEnabledProvider = FutureProvider.autoDispose<bool>((ref) async {
  ref.watch(dataVersionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return false;
  try {
    return await session.location.biometricFile.exists();
  } catch (_) {
    return false;
  }
});

/// Whether biometric authentication is usable on this device.
final biometricStatusProvider = FutureProvider.autoDispose<BiometricStatus>((
  ref,
) async {
  return ref.read(appServicesProvider).biometricPlatform.status();
});

/// In-memory decrypted-thumbnail cache, recreated (and the old one cleared)
/// whenever the session changes.
final thumbnailCacheProvider = Provider<ThumbnailCache>((ref) {
  ref.watch(sessionProvider);
  final cache = ThumbnailCache();
  ref.onDispose(cache.clear);
  return cache;
});

/// Loads a decrypted thumbnail through the cache, or returns null.
Future<Uint8List?> loadThumbnailBytes({
  required VaultItem item,
  required VaultSession session,
  required ThumbnailCache cache,
}) async {
  if (item.thumbFile == null) return null;
  final cached = cache.get(item.id);
  if (cached != null) return cached;
  final bytes = await session.blobStore.readBlobBytes(
    item: item,
    isThumb: true,
  );
  cache.put(item.id, bytes);
  return bytes;
}
