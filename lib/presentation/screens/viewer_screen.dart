import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:photo_view/photo_view.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../app/providers.dart';
import '../../core/crypto/crypto_exceptions.dart';
import '../../core/crypto/secure_bytes.dart';
import '../../domain/models.dart';
import '../widgets/album_picker.dart';
import '../widgets/common.dart';
import '../widgets/export_item_action.dart';

/// Full-screen media viewer: swipe left/right between the items that were
/// visible in the timeline / album / favorites list. Photos support pinch and
/// double-tap zoom (photo_view), rotation and rename; videos play with the
/// media_kit Material controls. Each page owns its decrypted resources and
/// releases them when it is disposed.
class ViewerScreen extends ConsumerStatefulWidget {
  final List<String> itemIds;
  final int initialIndex;

  /// Matches the [MediaGridTile.heroTag] scheme of the screen that opened the
  /// viewer, e.g. `timeline`, `favorites`, or `album-<albumId>`.
  final String heroTagPrefix;

  const ViewerScreen({
    super.key,
    required this.itemIds,
    this.initialIndex = 0,
    this.heroTagPrefix = 'gallery',
  });

  @override
  ConsumerState<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends ConsumerState<ViewerScreen> {
  late final PageController _pageController;
  late int _currentIndex;
  VaultItem? _currentItem;
  final Map<int, int> _rotations = {};

  @override
  void initState() {
    super.initState();
    final count = widget.itemIds.length;
    _currentIndex = count == 0 ? 0 : widget.initialIndex.clamp(0, count - 1);
    _pageController = PageController(initialPage: _currentIndex);
    _syncCurrentItem();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _syncCurrentItem() async {
    if (widget.itemIds.isEmpty) {
      if (mounted) setState(() => _currentItem = null);
      return;
    }
    final index = _currentIndex;
    final id = widget.itemIds[index];
    final session = ref.read(sessionProvider);
    if (session == null) return;
    try {
      final item = await session.repository.getItem(id);
      if (!mounted || index != _currentIndex) return;
      int? rotation;
      if (item != null && item.kind == ItemKind.photo) {
        try {
          final raw = await session.repository.getSetting('rotation_$id');
          final parsed = int.tryParse(raw ?? '') ?? 0;
          rotation = ((parsed % 4) + 4) % 4;
        } catch (_) {
          rotation = 0;
        }
      }
      if (!mounted || index != _currentIndex) return;
      setState(() {
        _currentItem = item;
        if (rotation != null) _rotations[index] = rotation;
      });
    } catch (_) {
      if (mounted && index == _currentIndex) {
        setState(() => _currentItem = null);
      }
    }
  }

  void _onPageChanged(int index) {
    setState(() {
      _currentIndex = index;
      _currentItem = null;
    });
    _syncCurrentItem();
  }

  Future<void> _toggleFavorite() async {
    final item = _currentItem;
    if (item == null) return;
    final controller = ref.read(appControllerProvider.notifier);
    try {
      await controller.toggleFavorite(item);
      if (mounted) {
        setState(
          () => _currentItem = item.copyWith(isFavorite: !item.isFavorite),
        );
      }
    } catch (_) {
      if (mounted) _showSnack('Could not update favorite.');
    }
  }

  Future<void> _rotatePhoto() async {
    final item = _currentItem;
    if (item == null || item.kind != ItemKind.photo) return;
    final index = _currentIndex;
    final next = ((_rotations[index] ?? 0) + 1) % 4;
    setState(() => _rotations[index] = next);
    try {
      await ref
          .read(sessionProvider)
          ?.repository
          .setSetting('rotation_${item.id}', '$next');
    } catch (_) {
      // Rotation still applies for this viewing session.
    }
  }

  Future<void> _addToAlbum() async {
    final item = _currentItem;
    if (item == null) return;
    final target = await pickOrCreateAlbum(context, ref);
    if (target == null || !mounted) return;
    try {
      await ref
          .read(appControllerProvider.notifier)
          .addToAlbum(target.id, item.id);
      if (mounted) _showSnack('Added to ${target.name}');
    } catch (_) {
      if (mounted) _showSnack('Could not add to album.');
    }
  }

  Future<void> _renameItem() async {
    final item = _currentItem;
    if (item == null) return;
    final newTitle = await _promptRename(context, item.title);
    if (newTitle == null || newTitle == item.title || !mounted) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    try {
      final updated = item.copyWith(title: newTitle);
      await session.repository.updateItem(updated);
      ref.read(appControllerProvider.notifier).notifyDataChanged();
      if (mounted) {
        setState(() => _currentItem = updated);
        _showSnack('Renamed.');
      }
    } catch (_) {
      if (mounted) _showSnack('Could not rename item.');
    }
  }

  Future<void> _showDetails() async {
    final item = _currentItem;
    final session = ref.read(sessionProvider);
    if (item == null || session == null) return;
    var albumNames = const <String>[];
    try {
      final ids = await session.repository.albumIdsForItem(item.id);
      final albums = await session.repository.listAlbums();
      albumNames = [
        for (final album in albums)
          if (ids.contains(album.id)) album.name,
      ];
    } catch (_) {
      albumNames = const <String>[];
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _DetailsSheet(item: item, albumNames: albumNames),
    );
  }

  Future<void> _exportItem() async {
    final item = _currentItem;
    if (item == null) return;
    await exportDecryptedItemFlow(context, ref, item);
  }

  Future<void> _moveToTrash() async {
    final item = _currentItem;
    if (item == null) return;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Move to trash?',
      message:
          'It will be kept for 30 days and then permanently deleted. '
          'You can restore it from Trash before then.',
      confirmLabel: 'Move to trash',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await ref.read(appControllerProvider.notifier).moveToTrash(item.id);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) _showSnack('Could not move to trash.');
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final item = _currentItem;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          item?.title ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        actions:
            item == null
                ? null
                : [
                  IconButton(
                    tooltip:
                        item.isFavorite
                            ? 'Remove from favorites'
                            : 'Add to favorites',
                    icon: Icon(
                      item.isFavorite
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      color:
                          item.isFavorite
                              ? const Color(0xFFF27E8A)
                              : Colors.white,
                    ),
                    onPressed: _toggleFavorite,
                  ),
                  if (item.kind == ItemKind.photo)
                    IconButton(
                      tooltip: 'Rotate',
                      icon: const Icon(
                        Icons.rotate_90_degrees_cw_rounded,
                        color: Colors.white,
                      ),
                      onPressed: _rotatePhoto,
                    ),
                  PopupMenuButton<String>(
                    tooltip: 'More options',
                    icon: const Icon(
                      Icons.more_vert_rounded,
                      color: Colors.white,
                    ),
                    color: const Color(0xFF1A2026),
                    onSelected: (value) {
                      switch (value) {
                        case 'album':
                          _addToAlbum();
                          break;
                        case 'rename':
                          _renameItem();
                          break;
                        case 'details':
                          _showDetails();
                          break;
                        case 'export':
                          _exportItem();
                          break;
                        case 'trash':
                          _moveToTrash();
                          break;
                      }
                    },
                    itemBuilder:
                        (_) => [
                          const PopupMenuItem(
                            value: 'album',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.collections_bookmark_outlined,
                                  size: 20,
                                ),
                                SizedBox(width: 12),
                                Text('Add to album'),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'rename',
                            child: Row(
                              children: [
                                Icon(Icons.edit_outlined, size: 20),
                                SizedBox(width: 12),
                                Text('Rename'),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'details',
                            child: Row(
                              children: [
                                Icon(Icons.info_outline_rounded, size: 20),
                                SizedBox(width: 12),
                                Text('Details'),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'export',
                            child: Row(
                              children: [
                                Icon(Icons.file_upload_outlined, size: 20),
                                SizedBox(width: 12),
                                Text('Export decrypted copy'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'trash',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline_rounded,
                                  size: 20,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  'Move to trash',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                  ),
                  const SizedBox(width: 4),
                ],
      ),
      body:
          widget.itemIds.isEmpty
              ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Text(
                    'This item is no longer available.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, height: 1.5),
                  ),
                ),
              )
              : PhotoViewGestureDetectorScope(
                axis: Axis.horizontal,
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: widget.itemIds.length,
                  onPageChanged: _onPageChanged,
                  itemBuilder: (context, index) {
                    final id = widget.itemIds[index];
                    return _ViewerPage(
                      key: ValueKey(id),
                      itemId: id,
                      heroTag: '${widget.heroTagPrefix}-$id',
                      isActive: index == _currentIndex,
                      rotation: _rotations[index] ?? 0,
                    );
                  },
                ),
              ),
    );
  }
}

class _ViewerPage extends ConsumerStatefulWidget {
  final String itemId;
  final String heroTag;
  final bool isActive;
  final int rotation;

  const _ViewerPage({
    super.key,
    required this.itemId,
    required this.heroTag,
    required this.isActive,
    required this.rotation,
  });

  @override
  ConsumerState<_ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends ConsumerState<_ViewerPage> {
  VaultItem? _item;
  bool _loading = true;
  String? _error;
  Uint8List? _imageBytes;
  Uint8List? _thumbBytes;
  File? _videoFile;

  Player? _player;
  VideoController? _videoController;
  StreamSubscription<PlayerLog>? _playerLogSub;
  Timer? _playbackWatchdog;
  int _playbackGeneration = 0;
  int _videoAttempt = 0;
  bool _softwareDecode = false;
  bool _videoStarting = false;
  String? _playbackError;
  bool _wakelockHeld = false;

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _completedSub;
  int _durationMs = 0;
  int _lastPositionMs = 0;
  int _resumePositionMs = 0;
  int _lastPersistedPositionMs = 0;
  bool _positionRestored = false;
  double _rate = 1.0;

  @override
  void initState() {
    super.initState();
    _thumbBytes = ref.read(thumbnailCacheProvider).get(widget.itemId);
    _load();
  }

  Future<void> _load() async {
    final session = ref.read(sessionProvider);
    if (session == null) return;
    try {
      final item = await session.repository.getItem(widget.itemId);
      if (!mounted) return;
      if (item == null || item.kind == ItemKind.note) {
        setState(() {
          _loading = false;
          _error = 'This item is no longer available.';
        });
        return;
      }
      setState(() => _item = item);
      if (item.kind == ItemKind.photo) {
        final bytes = await session.blobStore.readBlobBytes(
          item: item,
          isThumb: false,
        );
        if (!mounted) return;
        setState(() {
          _imageBytes = bytes;
          _loading = false;
        });
        return;
      }

      await _loadVideoPreferences(item.id);
      if (!mounted) return;
      // Video. Hold a wakelock from BEFORE decryption starts: a 25-minute MKV
      // is a large blob and decrypting it can take a while; without this the
      // screen could time out, auto-lock and cancel the whole playback load.
      await _holdWakelock();
      if (!mounted) return;
      final services = ref.read(appServicesProvider);
      final ext = _videoExtension(item.mimeType, item.title);
      final tmp = File(
        '${services.videoTempDir.path}${Platform.pathSeparator}'
        '${DateTime.now().microsecondsSinceEpoch}.$ext',
      );
      // Assign before decrypting so dispose() cleans up a partial file too.
      _videoFile = tmp;
      try {
        await session.blobStore.decryptToFile(item: item, destination: tmp);
      } catch (e) {
        await _deleteTempFile(tmp);
        if (identical(_videoFile, tmp)) _videoFile = null;
        await _releaseWakelock();
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = _describeDecryptError(e);
        });
        return;
      }
      if (!mounted) return;
      setState(() => _loading = false);
      await _startPlayback(attempt: 0, software: false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not open this item.';
      });
    }
  }

  Future<void> _loadVideoPreferences(String id) async {
    final session = ref.read(sessionProvider);
    if (session == null) return;
    try {
      final rawPos = await session.repository.getSetting('video_pos_$id');
      final rawRate = await session.repository.getSetting('video_rate');
      final pos = int.tryParse(rawPos ?? '') ?? 0;
      final rate = double.tryParse(rawRate ?? '') ?? 1.0;
      if (!mounted) return;
      _resumePositionMs = pos > 0 ? pos : 0;
      _lastPersistedPositionMs = _resumePositionMs;
      _rate = (rate >= 0.25 && rate <= 4.0) ? rate : 1.0;
    } catch (_) {
      // Defaults: start at 0 and 1.0x.
    }
  }

  void _maybePersistPosition(int ms) {
    if (_durationMs > 0 && ms > _durationMs - 2000) {
      if (_lastPersistedPositionMs != 0) {
        _lastPersistedPositionMs = 0;
        _resumePositionMs = 0;
        _persistPosition(0);
      }
      return;
    }
    if (ms < 1000) return;
    if ((ms - _lastPersistedPositionMs).abs() < 3000) return;
    _lastPersistedPositionMs = ms;
    _resumePositionMs = ms;
    _persistPosition(ms);
  }

  void _savePositionNow() {
    if (!_positionRestored || _durationMs <= 0) return;
    final ms = _lastPositionMs;
    final saveMs = ms > _durationMs - 2000 ? 0 : ms;
    if (saveMs == _lastPersistedPositionMs) return;
    _lastPersistedPositionMs = saveMs;
    _resumePositionMs = saveMs;
    _persistPosition(saveMs);
  }

  Future<void> _persistPosition(int ms) async {
    final session = ref.read(sessionProvider);
    if (session == null || session.isClosed) return;
    try {
      await session.repository.setSetting('video_pos_${widget.itemId}', '$ms');
    } catch (_) {
      // Position persistence is best effort.
    }
  }

  String _describeDecryptError(Object error) {
    if (error is AuthenticationException || error is VaultFormatException) {
      return 'This video file appears to be damaged and could not be decrypted.';
    }
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      final message = (error.osError?.message ?? error.message).toLowerCase();
      if (code == 28 ||
          message.contains('no space') ||
          message.contains('enospc')) {
        return 'Not enough free storage to prepare this video for playback. '
            'Free up space and try again.';
      }
    }
    return 'Could not prepare this video for playback.';
  }

  Future<void> _holdWakelock() async {
    if (_wakelockHeld) return;
    _wakelockHeld = true;
    try {
      await WakelockPlus.enable();
    } catch (_) {
      // Not fatal.
    }
  }

  Future<void> _releaseWakelock() async {
    if (!_wakelockHeld) return;
    _wakelockHeld = false;
    try {
      await WakelockPlus.disable();
    } catch (_) {
      // Not fatal.
    }
  }

  void _cancelWatchdog() {
    _playbackWatchdog?.cancel();
    _playbackWatchdog = null;
  }

  Future<void> _cancelPlayerStreams() async {
    final subs = <StreamSubscription?>[
      _playerLogSub,
      _positionSub,
      _durationSub,
      _completedSub,
    ];
    _playerLogSub = null;
    _positionSub = null;
    _durationSub = null;
    _completedSub = null;
    for (final sub in subs) {
      if (sub == null) continue;
      try {
        await sub.cancel();
      } catch (_) {}
    }
  }

  String _sanitizePlayerMessage(String message) {
    var text = message.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
    final tmp = _videoFile;
    if (tmp != null) {
      text = text.replaceAll(tmp.path, 'video');
      text = text.replaceAll(Uri.file(tmp.path).toString(), 'video');
    }
    try {
      final dir = ref.read(appServicesProvider).videoTempDir.path;
      text = text.replaceAll(dir, '');
    } catch (_) {}
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length > 220) text = '${text.substring(0, 220)}…';
    return text;
  }

  void _markVideoStarted(int generation) {
    if (!mounted || generation != _playbackGeneration) return;
    _cancelWatchdog();
    if (_videoStarting) {
      setState(() => _videoStarting = false);
    }
  }

  /// Starts (or retries) playback. The first attempt uses hardware decoding;
  /// on a player error, an open failure, or a first-frame timeout we
  /// automatically recreate the player with software decoding, which fixes
  /// MKV/HEVC/VP9 files whose hardware decoder path fails on some devices.
  Future<void> _startPlayback({
    required int attempt,
    required bool software,
  }) async {
    final tmp = _videoFile;
    if (tmp == null || !mounted) return;
    final resumeAtMs =
        _lastPositionMs > 1000 ? _lastPositionMs : _resumePositionMs;
    _resumePositionMs = resumeAtMs;
    _lastPositionMs = 0;
    _durationMs = 0;
    _positionRestored = false;
    final generation = ++_playbackGeneration;
    _cancelWatchdog();
    final previous = _player;
    _player = null;
    if (mounted) {
      setState(() {
        _videoController = null;
        _playbackError = null;
        _videoStarting = true;
        _videoAttempt = attempt;
        _softwareDecode = software;
      });
    }
    await _cancelPlayerStreams();
    if (previous != null) {
      try {
        await previous.dispose();
      } catch (_) {}
    }
    if (!mounted || generation != _playbackGeneration) return;

    final player = Player(
      configuration: const PlayerConfiguration(title: 'Vault Gallery'),
    );
    final controller = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: !software,
      ),
    );
    _player = player;
    _playerLogSub = player.stream.log.listen((log) {
      if (!mounted || generation != _playbackGeneration) return;
      if (log.level != 'error') return;
      // Ignore audio-decoder errors (video can still play; libmpv decodes all
      // common audio codecs so these are rare/transient). Treat video decoder,
      // player, stream and file errors as playback failures.
      if (log.prefix == 'ad') return;
      const fatalPrefixes = {'vd', 'cplayer', 'stream', 'file'};
      final isFatal =
          fatalPrefixes.contains(log.prefix) ||
          (log.prefix == 'ffmpeg' && log.text.startsWith('tcp:'));
      if (!isFatal) return;
      final text = log.text.trim();
      if (text.isEmpty) return;
      _handlePlaybackFailure(
        'Player error: ${_sanitizePlayerMessage(text)}',
        generation,
      );
    });
    var openCompleted = false;
    void restoreSavedPosition() {
      if (!openCompleted || _durationMs <= 0 || _positionRestored) return;
      _positionRestored = true;
      final target = _resumePositionMs;
      if (target > 1000 && target < _durationMs - 2000) {
        unawaited(_seekPlayer(player, Duration(milliseconds: target)));
      } else if (target >= _durationMs - 2000) {
        _resumePositionMs = 0;
        _lastPositionMs = 0;
      }
    }

    _positionSub = player.stream.position.listen((position) {
      if (!mounted || generation != _playbackGeneration) return;
      final ms = position.inMilliseconds;
      _lastPositionMs = ms;
      if (!_positionRestored || _durationMs <= 0) return;
      if (ms > 0) _maybePersistPosition(ms);
    });
    _durationSub = player.stream.duration.listen((duration) {
      if (!mounted || generation != _playbackGeneration) return;
      final ms = duration.inMilliseconds;
      if (ms <= 0) return;
      _durationMs = ms;
      restoreSavedPosition();
    });
    _completedSub = player.stream.completed.listen((completed) {
      if (!mounted || generation != _playbackGeneration || !completed) return;
      _lastPositionMs = 0;
      _resumePositionMs = 0;
      _lastPersistedPositionMs = 0;
      _persistPosition(0);
    });

    setState(() => _videoController = controller);
    // First *rendered frame* (not just parsed video parameters) marks the
    // video as started; otherwise a black-screen hardware decode failure would
    // never trigger the software-decoding fallback.
    unawaited(
      controller.waitUntilFirstFrameRendered
          .then((_) {
            _markVideoStarted(generation);
          })
          .catchError((_) {}),
    );

    // Give the Video widget a frame to attach the native surface before
    // opening the media (helps hardware decoders initialize reliably).
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || generation != _playbackGeneration) return;
    try {
      await player.open(Media(tmp.path), play: true);
    } catch (e) {
      if (!mounted || generation != _playbackGeneration) return;
      _handlePlaybackFailure(
        'Could not open video: ${_sanitizePlayerMessage(e.toString())}',
        generation,
      );
      return;
    }
    if (!mounted || generation != _playbackGeneration) return;
    openCompleted = true;
    if (_rate != 1.0) {
      try {
        await player.setRate(_rate);
      } catch (_) {}
    }
    restoreSavedPosition();
    if (_videoStarting) {
      _playbackWatchdog = Timer(Duration(seconds: software ? 25 : 12), () {
        if (!mounted || generation != _playbackGeneration || !_videoStarting) {
          return;
        }
        _handlePlaybackFailure(
          software
              ? 'Playback did not start (software decoding).'
              : 'Playback did not start (hardware decoding).',
          generation,
        );
      });
    }
  }

  void _handlePlaybackFailure(String message, int generation) {
    if (!mounted || generation != _playbackGeneration) return;
    _playbackGeneration++;
    _cancelWatchdog();
    if (!_softwareDecode) {
      // Hardware decode failed: retry once with software decoding.
      unawaited(_startPlayback(attempt: _videoAttempt + 1, software: true));
      return;
    }
    final oldPlayer = _player;
    _player = null;
    _videoController = null;
    unawaited(_cancelPlayerStreams());
    if (oldPlayer != null) {
      unawaited(oldPlayer.dispose().catchError((_) {}));
    }
    if (mounted) {
      setState(() {
        _videoStarting = false;
        _playbackError = message;
      });
    }
  }

  Future<void> _setRate(double rate) async {
    setState(() => _rate = rate);
    final player = _player;
    if (player != null) {
      try {
        await player.setRate(rate);
      } catch (_) {}
    }
    final session = ref.read(sessionProvider);
    if (session == null || session.isClosed) return;
    try {
      await session.repository.setSetting('video_rate', '$rate');
    } catch (_) {
      // Preference persistence is best effort.
    }
  }

  Future<void> _showSpeedSheet() async {
    final scheme = Theme.of(context).colorScheme;
    const options = <double>[0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
    final chosen = await showModalBottomSheet<double>(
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
                      Icon(
                        Icons.speed_rounded,
                        size: 20,
                        color: scheme.onSurface,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Playback speed',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final option in options)
                  ListTile(
                    leading: Icon(
                      (option - _rate).abs() < 0.001
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color:
                          (option - _rate).abs() < 0.001
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                    ),
                    title: Text('${_formatPlaybackRate(option)}x'),
                    onTap: () => Navigator.pop(ctx, option),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
    );
    if (chosen != null) await _setRate(chosen);
  }

  Future<void> _showTrackSheet() async {
    final player = _player;
    if (player == null) return;
    var tracks = player.state.tracks;
    var track = player.state.track;
    final scheme = Theme.of(context).colorScheme;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: scheme.surfaceContainerHigh,
      showDragHandle: true,
      isScrollControlled: true,
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, setSheetState) {
              Widget section(String label) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              );
              Widget tile({
                required String label,
                required bool selected,
                required VoidCallback onTap,
              }) {
                return ListTile(
                  dense: true,
                  leading: Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  title: Text(label),
                  onTap: () {
                    onTap();
                    setSheetState(() {});
                  },
                );
              }

              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.7,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
                        child: Text(
                          'Audio & subtitles',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      section('Audio'),
                      for (final audio in tracks.audio)
                        tile(
                          label: _trackLabel(
                            audio.id,
                            audio.title,
                            audio.language,
                            audio: true,
                          ),
                          selected: track.audio.id == audio.id,
                          onTap: () {
                            track = track.copyWith(audio: audio);
                            unawaited(
                              player.setAudioTrack(audio).catchError((_) {}),
                            );
                          },
                        ),
                      section('Subtitles'),
                      for (final subtitle in tracks.subtitle)
                        tile(
                          label: _trackLabel(
                            subtitle.id,
                            subtitle.title,
                            subtitle.language,
                            audio: false,
                          ),
                          selected: track.subtitle.id == subtitle.id,
                          onTap: () {
                            track = track.copyWith(subtitle: subtitle);
                            unawaited(
                              player
                                  .setSubtitleTrack(subtitle)
                                  .catchError((_) {}),
                            );
                          },
                        ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              );
            },
          ),
    );
  }

  MaterialVideoControlsThemeData _controlsTheme({required bool fullscreen}) {
    final bottomInset = fullscreen ? 52.0 : 44.0;
    return MaterialVideoControlsThemeData(
      displaySeekBar: true,
      seekOnDoubleTap: true,
      speedUpOnLongPress: true,
      volumeGesture: true,
      brightnessGesture: true,
      visibleOnMount: true,
      backdropColor: const Color(0x66000000),
      seekBarHeight: 4.0,
      seekBarThumbSize: 16.0,
      seekBarContainerHeight: 44.0,
      seekBarMargin: EdgeInsets.only(left: 12, right: 12, bottom: bottomInset),
      bottomButtonBarMargin: EdgeInsets.only(
        left: 12,
        right: 8,
        bottom: bottomInset,
      ),
      bottomButtonBar: [
        const MaterialPositionIndicator(),
        const Spacer(),
        MaterialCustomButton(
          icon: const Icon(Icons.speed_rounded),
          onPressed: _showSpeedSheet,
        ),
        MaterialCustomButton(
          icon: const Icon(Icons.tune_rounded),
          onPressed: _showTrackSheet,
        ),
        const MaterialFullscreenButton(),
      ],
    );
  }

  void _retryPlayback() {
    unawaited(_startPlayback(attempt: 0, software: false));
  }

  Future<void> _pauseQuietly() async {
    try {
      await _player?.pause();
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant _ViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      _pauseQuietly();
      _savePositionNow();
    }
  }

  @override
  void dispose() {
    _savePositionNow();
    _playbackGeneration++;
    _cancelWatchdog();
    final errorSub = _playerLogSub;
    _playerLogSub = null;
    if (errorSub != null) unawaited(errorSub.cancel());
    final player = _player;
    _player = null;
    _videoController = null;
    final file = _videoFile;
    _videoFile = null;
    if (_wakelockHeld) {
      _wakelockHeld = false;
      unawaited(_disableWakelockQuietly());
    }
    if (player != null) {
      unawaited(player.dispose().whenComplete(() => _deleteTempFile(file)));
    } else {
      _deleteTempFile(file);
    }
    super.dispose();
  }

  Future<void> _disableWakelockQuietly() async {
    try {
      await WakelockPlus.disable();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    if (_loading) {
      final thumb = _thumbBytes;
      child = ColoredBox(
        color: Colors.black,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (thumb != null)
                SizedBox(
                  width: 220,
                  height: 220,
                  child: Image.memory(
                    thumb,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
              const SizedBox(height: 20),
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
              if (_item?.kind == ItemKind.video) ...[
                const SizedBox(height: 12),
                const Text(
                  'Preparing video…',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
      );
    } else if (_error != null || _item == null) {
      child = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _error ?? 'Could not open this item.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, height: 1.5),
          ),
        ),
      );
    } else if (_item!.kind == ItemKind.photo) {
      child = _buildPhoto();
    } else {
      child = _buildVideo();
    }
    return Hero(tag: widget.heroTag, child: child);
  }

  /// Decodes huge photos at a capped resolution (longest edge ≤ 4096 px) so a
  /// 50 MP image can't allocate a full-size bitmap and OOM the viewer.
  ImageProvider _photoImageProvider(Uint8List bytes) {
    final item = _item;
    final width = item?.width;
    final height = item?.height;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return MemoryImage(bytes);
    }
    const maxDimension = 4096;
    final longest = math.max(width, height);
    if (longest <= maxDimension) return MemoryImage(bytes);
    final scale = maxDimension / longest;
    final targetWidth = math.max(1, (width * scale).round());
    final targetHeight = math.max(1, (height * scale).round());
    return ResizeImage(
      MemoryImage(bytes),
      width: targetWidth,
      height: targetHeight,
      policy: ResizeImagePolicy.fit,
      allowUpscaling: false,
    );
  }

  Widget _buildPhoto() {
    final bytes = _imageBytes;
    if (bytes == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final photo = PhotoView(
      key: ValueKey('photo-${widget.itemId}-${widget.rotation}'),
      imageProvider: _photoImageProvider(bytes),
      backgroundDecoration: const BoxDecoration(color: Colors.black),
      gaplessPlayback: true,
      minScale: PhotoViewComputedScale.contained,
      maxScale: PhotoViewComputedScale.covered * 5.0,
      initialScale: PhotoViewComputedScale.contained,
      filterQuality: FilterQuality.medium,
    );
    final turns = widget.rotation % 4;
    if (turns == 0) {
      return SizedBox.expand(child: photo);
    }
    return SizedBox.expand(
      child: RotatedBox(quarterTurns: turns, child: photo),
    );
  }

  Widget _buildPlaybackError() {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_outlined,
                size: 54,
                color: Colors.white70,
              ),
              const SizedBox(height: 16),
              const Text(
                'This video could not be played',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'The file may use a codec or container this device cannot '
                'decode, or the phone is low on memory.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: Colors.white70,
                ),
              ),
              if (_playbackError != null &&
                  _playbackError!.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A2026),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _playbackError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: Color(0xFFB7C2CB),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _retryPlayback,
                icon: const Icon(Icons.refresh_rounded, size: 19),
                label: const Text('Try again'),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF7ED9B6),
                ),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVideo() {
    if (_playbackError != null) return _buildPlaybackError();
    final controller = _videoController;
    if (controller == null) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
              SizedBox(height: 12),
              Text(
                'Starting playback…',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MaterialVideoControlsTheme(
            normal: _controlsTheme(fullscreen: false),
            fullscreen: _controlsTheme(fullscreen: true),
            child: Video(
              // A fresh Video state is required when the controller changes
              // on hardware→software fallback.
              key: ObjectKey(controller),
              controller: controller,
              controls: MaterialVideoControls,
              fit: BoxFit.contain,
              fill: Colors.black,
              wakelock: false,
            ),
          ),
          if (_videoStarting)
            IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x99000000),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Preparing video…',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DetailsSheet extends StatelessWidget {
  final VaultItem item;
  final List<String> albumNames;

  const _DetailsSheet({required this.item, required this.albumNames});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kindLabel = switch (item.kind) {
      ItemKind.photo => 'Photo',
      ItemKind.video => 'Video',
      ItemKind.note => 'Note',
    };
    final rows = <(String, String)>[
      ('Title', item.title),
      ('Type', kindLabel),
      ('Size', formatBytes(item.sizeBytes)),
      if (item.takenAtMs != null) ('Taken', formatShortDate(item.takenAtMs!)),
      ('Imported', formatShortDate(item.importedAtMs)),
      if (item.width != null && item.height != null)
        ('Dimensions', '${item.width} × ${item.height}'),
      if (item.durationMs != null)
        ('Duration', formatDuration(item.durationMs!)),
      if (item.mimeType != null && item.mimeType!.isNotEmpty)
        ('File type', item.mimeType!),
      ('Albums', albumNames.isEmpty ? 'None' : albumNames.join(', ')),
      ('SHA-256', bytesToHex(item.sha256)),
    ];

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Details',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              for (final (label, value) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 96,
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child:
                            label == 'SHA-256'
                                ? Text(
                                  value,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                    height: 1.45,
                                  ),
                                )
                                : Text(
                                  value,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    height: 1.35,
                                  ),
                                ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<String?> _promptRename(BuildContext context, String currentTitle) async {
  final controller = TextEditingController(text: currentTitle);
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<String>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          backgroundColor: scheme.surfaceContainerHigh,
          title: const Text('Rename'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 120,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Title',
              counterText: '',
            ),
            onSubmitted: (value) {
              final trimmed = value.trim();
              Navigator.pop(ctx, trimmed.isEmpty ? null : trimmed);
            },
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
                final trimmed = controller.text.trim();
                Navigator.pop(ctx, trimmed.isEmpty ? null : trimmed);
              },
              child: const Text('Save'),
            ),
          ],
        ),
  );
  controller.dispose();
  return result;
}

Future<void> _seekPlayer(Player player, Duration position) async {
  try {
    await player.seek(position);
  } catch (_) {}
}

String _formatPlaybackRate(double rate) {
  if ((rate - rate.roundToDouble()).abs() < 0.001) {
    return rate.round().toString();
  }
  return rate
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

String _trackLabel(
  String id,
  String? title,
  String? language, {
  required bool audio,
}) {
  if (id == 'auto') return 'Auto';
  if (id == 'no') return audio ? 'No audio' : 'Off';
  final cleanTitle = title?.trim() ?? '';
  final cleanLanguage = language?.trim() ?? '';
  if (cleanTitle.isNotEmpty && cleanLanguage.isNotEmpty) {
    return '$cleanTitle ($cleanLanguage)';
  }
  if (cleanTitle.isNotEmpty) return cleanTitle;
  if (cleanLanguage.isNotEmpty) return cleanLanguage;
  return '${audio ? 'Audio' : 'Subtitle'} $id';
}

String _videoExtension(String? mime, String title) {
  switch (mime?.toLowerCase()) {
    case 'video/mp4':
      return 'mp4';
    case 'video/webm':
      return 'webm';
    case 'video/quicktime':
    case 'video/mov':
      return 'mov';
    case 'video/3gpp':
      return '3gp';
    case 'video/x-matroska':
      return 'mkv';
  }
  final dot = title.lastIndexOf('.');
  if (dot > 0) {
    final ext = title.substring(dot + 1).toLowerCase();
    if (const {'mp4', 'webm', 'mov', '3gp', 'mkv', 'm4v'}.contains(ext)) {
      return ext;
    }
  }
  return 'mp4';
}

Future<void> _deleteTempFile(File? file) async {
  if (file == null) return;
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {}
}
