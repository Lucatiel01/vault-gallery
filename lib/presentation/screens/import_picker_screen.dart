import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../app/app_controller.dart';
import '../../app/app_services.dart';
import '../../app/providers.dart';
import '../../domain/import_service.dart';
import '../../domain/models.dart';
import '../widgets/common.dart';

enum _RowStatus {
  queued,
  running,
  verified,
  done,
  kept,
  duplicate,
  failed,
  cancelled,
}

class _ImportRow {
  final AssetEntity asset;
  final Future<Uint8List?> thumbnail;
  _RowStatus status = _RowStatus.queued;
  ImportStage? stage;
  String? error;
  ImportOutcome? prepared;

  _ImportRow({required this.asset, required this.thumbnail});
}

/// Picks photos/videos from the device gallery and runs the journaled import
/// pipeline (copy, verify, duplicate check, then request deletion of
/// originals). During the run it shows per-item status with cancel + retry.
class ImportPickerScreen extends ConsumerStatefulWidget {
  const ImportPickerScreen({super.key});

  @override
  ConsumerState<ImportPickerScreen> createState() => _ImportPickerScreenState();
}

class _ImportPickerScreenState extends ConsumerState<ImportPickerScreen> {
  PermissionState? _permission;
  AssetPathEntity? _path;
  final List<AssetEntity> _assets = [];
  final Set<String> _selected = {};
  final Map<String, Future<Uint8List?>> _thumbFutures = {};
  int _page = 0;
  int _sessionToken = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  // Run state (non-null while showing per-item progress / results).
  List<_ImportRow>? _rows;
  bool _running = false;
  bool _cancelRequested = false;
  bool _gridStale = false;
  bool _deleteOriginals = true;

  @override
  void initState() {
    super.initState();
    _loadDeletePreference();
    _requestAndLoad();
  }

  Future<void> _loadDeletePreference() async {
    final session = ref.read(sessionProvider);
    if (session == null) return;
    try {
      final raw = await session.repository.getSetting(
        ImportService.deleteOriginalsSettingKey,
      );
      if (!mounted) return;
      setState(() => _deleteOriginals = raw != 'false');
    } catch (_) {
      // Default (delete originals) stays in effect.
    }
  }

  Future<void> _setDeleteOriginals(bool value) async {
    if (_running) return;
    final session = ref.read(sessionProvider);
    setState(() => _deleteOriginals = value);
    if (session == null) return;
    try {
      await session.repository.setSetting(
        ImportService.deleteOriginalsSettingKey,
        value ? 'true' : 'false',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _deleteOriginals = !value);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save import preference.')),
      );
    }
  }

  Future<void> _requestAndLoad() async {
    final controller = ref.read(appControllerProvider.notifier);
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final state = await controller.runWithSystemDialog(
        () => PhotoManager.requestPermissionExtend(),
      );
      if (!mounted) return;
      setState(() => _permission = state);
      if (state != PermissionState.authorized &&
          state != PermissionState.limited) {
        setState(() => _loading = false);
        return;
      }
      await _reload();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not access the device gallery.';
      });
    }
  }

  Future<void> _reload() async {
    final token = ++_sessionToken;
    if (mounted) {
      setState(() {
        _loading = true;
        _hasMore = true;
        _page = 0;
        _assets.clear();
        _selected.clear();
        _thumbFutures.clear();
        _error = null;
        _gridStale = false;
      });
    }
    try {
      // photo_manager's default order is MediaStore._ID ascending (oldest
      // first). Ask for newest first so recent photos are at the top.
      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: const [
            OrderOption(type: OrderOptionType.createDate, asc: false),
          ],
        ),
      );
      if (!mounted || token != _sessionToken) return;
      if (paths.isEmpty) {
        setState(() {
          _path = null;
          _loading = false;
          _hasMore = false;
        });
        return;
      }
      _path = paths.first;
      setState(() => _loading = false);
      await _loadNextPage(token);
    } catch (_) {
      if (!mounted || token != _sessionToken) return;
      setState(() {
        _loading = false;
        _error = 'Could not read the device gallery.';
      });
    }
  }

  Future<void> _loadNextPage(int token) async {
    final path = _path;
    if (path == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final fetched = await path.getAssetListPaged(page: _page, size: 60);
      if (!mounted || token != _sessionToken) return;
      setState(() {
        for (final asset in fetched) {
          if (asset.type == AssetType.image || asset.type == AssetType.video) {
            _assets.add(asset);
          }
        }
        _page++;
        _hasMore = fetched.length == 60;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted && token == _sessionToken) {
        setState(() {
          _loadingMore = false;
          _hasMore = false;
        });
      }
    }
  }

  Future<Uint8List?> _thumbnailFor(AssetEntity asset) {
    return _thumbFutures.putIfAbsent(
      asset.id,
      () => asset.thumbnailDataWithSize(
        const ThumbnailSize.square(256),
        quality: 70,
      ),
    );
  }

  void _toggle(AssetEntity asset) {
    if (_running) return;
    setState(() {
      if (_selected.contains(asset.id)) {
        _selected.remove(asset.id);
      } else {
        _selected.add(asset.id);
      }
    });
  }

  _RowStatus _rowStatusFor(ImportJobState state) {
    switch (state) {
      case ImportJobState.verified:
        return _RowStatus.verified;
      case ImportJobState.done:
        return _RowStatus.done;
      case ImportJobState.kept:
        return _RowStatus.kept;
      case ImportJobState.skipped:
        return _RowStatus.duplicate;
      default:
        return _RowStatus.failed;
    }
  }

  Future<void> _startImport() async {
    if (_running || _rows != null || _selected.isEmpty) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final services = ref.read(appServicesProvider);
    final controller = ref.read(appControllerProvider.notifier);
    final selectedAssets = _assets
        .where((a) => _selected.contains(a.id))
        .toList(growable: false);
    if (selectedAssets.isEmpty) return;
    FocusScope.of(context).unfocus();

    final rows = [
      for (final asset in selectedAssets)
        _ImportRow(asset: asset, thumbnail: _thumbnailFor(asset)),
    ];
    setState(() {
      _rows = rows;
      _running = true;
      _cancelRequested = false;
    });

    final importer = services.createImportService(session);
    await _runRows(rows, importer, services, controller);
    if (!mounted) return;
    setState(() {
      _running = false;
      _cancelRequested = false;
    });
    // Refresh gallery contents for the next selection round; the run view
    // stays visible because it reads from `_rows`.
    await _reload();
  }

  /// Imports [rows] (copy + verify), then requests deletion of all verified
  /// originals in one platform call when the remembered choice is "delete".
  /// With "keep originals" no deletion prompt is shown and jobs end KEPT.
  Future<void> _runRows(
    List<_ImportRow> rows,
    ImportService importer,
    AppServices services,
    AppController controller,
  ) async {
    final deleteOriginals = _deleteOriginals;
    final prepared = <_ImportRow>[];
    for (final row in rows) {
      if (!mounted) return;
      if (_cancelRequested) break;
      await _prepareRow(
        row,
        importer,
        services,
        controller,
        keepOriginal: !deleteOriginals,
      );
      if (row.status == _RowStatus.verified) prepared.add(row);
    }
    if (!mounted) return;
    if (deleteOriginals && prepared.isNotEmpty) {
      await _deletePreparedRows(prepared, importer, controller);
    }
  }

  Future<void> _deletePreparedRows(
    List<_ImportRow> prepared,
    ImportService importer,
    AppController controller,
  ) async {
    final rowByJob = <String, _ImportRow>{
      for (final row in prepared)
        if (row.prepared != null) row.prepared!.jobId: row,
    };
    final outcomes = <String, ImportOutcome>{};
    try {
      final results = await controller.runWithSystemDialog(
        () => importer.deleteOriginalsBatch(
          [
            for (final row in prepared)
              if (row.prepared != null) row.prepared!,
          ],
          onDeletingOriginal: (jobId) {
            if (!mounted) return;
            final row = rowByJob[jobId];
            if (row == null) return;
            setState(() {
              row.status = _RowStatus.running;
              row.stage = ImportStage.deletingOriginal;
            });
          },
        ),
      );
      for (final result in results) {
        outcomes[result.jobId] = result;
      }
    } catch (_) {
      // Fall through: rows without an outcome are marked failed below.
    }
    if (!mounted) return;
    setState(() {
      for (final row in prepared) {
        final preparedOutcome = row.prepared;
        final outcome =
            preparedOutcome == null ? null : outcomes[preparedOutcome.jobId];
        if (outcome == null) {
          row.status = _RowStatus.failed;
          row.error = 'Could not request original deletion';
        } else {
          row.status = _rowStatusFor(outcome.state);
          row.error = outcome.error;
        }
        row.stage = null;
        row.prepared = null;
      }
    });
    controller.notifyDataChanged();
  }

  Future<void> _prepareRow(
    _ImportRow row,
    ImportService importer,
    AppServices services,
    AppController controller, {
    required bool keepOriginal,
  }) async {
    if (!mounted) return;
    setState(() {
      row.status = _RowStatus.running;
      row.stage = ImportStage.copying;
      row.error = null;
      row.prepared = null;
    });
    try {
      final sourceAsset = await services.mediaSource.describeAsset(row.asset);
      if (sourceAsset == null) {
        if (!mounted) return;
        setState(() {
          row.status = _RowStatus.failed;
          row.stage = null;
          row.error = 'Original is no longer available';
        });
        return;
      }
      final outcome = await controller.runWithSystemDialog(
        () => importer.importAssetPrepared(
          sourceAsset,
          keepOriginal: keepOriginal,
          onStage: (stage) {
            if (!mounted || row.status != _RowStatus.running) return;
            setState(() => row.stage = stage);
          },
        ),
      );
      if (!mounted) return;
      setState(() {
        row.status = _rowStatusFor(outcome.state);
        row.stage = null;
        row.error = outcome.error;
        row.prepared =
            outcome.state == ImportJobState.verified ? outcome : null;
      });
      controller.notifyDataChanged();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        row.status = _RowStatus.failed;
        row.stage = null;
        row.error = 'Could not import this item';
        row.prepared = null;
      });
    }
  }

  void _cancelImport() {
    if (!_running || _cancelRequested) return;
    setState(() {
      _cancelRequested = true;
      final rows = _rows;
      if (rows != null) {
        for (final row in rows) {
          if (row.status == _RowStatus.queued) {
            row.status = _RowStatus.cancelled;
          }
        }
      }
    });
  }

  Future<void> _retryRow(int index) async {
    final rows = _rows;
    if (rows == null || _running) return;
    if (index < 0 || index >= rows.length) return;
    final row = rows[index];
    if (row.status != _RowStatus.failed && row.status != _RowStatus.cancelled) {
      return;
    }
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final services = ref.read(appServicesProvider);
    final controller = ref.read(appControllerProvider.notifier);
    final importer = services.createImportService(session);
    setState(() {
      _running = true;
      _cancelRequested = false;
      row.status = _RowStatus.queued;
      row.stage = null;
      row.error = null;
      row.prepared = null;
    });
    await _runRows([row], importer, services, controller);
    if (!mounted) return;
    _gridStale = true;
    setState(() {
      _running = false;
      _cancelRequested = false;
    });
  }

  Future<void> _retryFailed() async {
    final rows = _rows;
    if (rows == null || _running) return;
    final candidates = rows
        .where(
          (r) =>
              r.status == _RowStatus.failed || r.status == _RowStatus.cancelled,
        )
        .toList(growable: false);
    if (candidates.isEmpty) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final services = ref.read(appServicesProvider);
    final controller = ref.read(appControllerProvider.notifier);
    final importer = services.createImportService(session);
    setState(() {
      _running = true;
      _cancelRequested = false;
      for (final row in candidates) {
        row.status = _RowStatus.queued;
        row.stage = null;
        row.error = null;
        row.prepared = null;
      }
    });
    await _runRows(candidates, importer, services, controller);
    if (!mounted) return;
    _gridStale = true;
    setState(() {
      _running = false;
      _cancelRequested = false;
    });
  }

  void _backToPicker() {
    if (_running) return;
    setState(() {
      _rows = null;
      _cancelRequested = false;
    });
    if (_gridStale || (!_loading && _assets.isEmpty)) {
      _gridStale = false;
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = _rows;
    final showingRun = rows != null;
    final runningCount =
        rows == null
            ? 0
            : rows.where((r) => r.status == _RowStatus.running).length;
    final completedCount =
        rows == null
            ? 0
            : rows
                .where(
                  (r) =>
                      r.status != _RowStatus.queued &&
                      r.status != _RowStatus.running,
                )
                .length;

    return PopScope(
      canPop: !_running && !showingRun,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _running) return;
        if (showingRun) _backToPicker();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed:
                _running
                    ? null
                    : showingRun
                    ? _backToPicker
                    : () => Navigator.of(context).maybePop(),
          ),
          title: Text(
            showingRun
                ? (_running ? 'Importing…' : 'Import results')
                : (_selected.isEmpty
                    ? 'Import from device'
                    : '${_selected.length} selected'),
          ),
          actions:
              showingRun && _running
                  ? [
                    Padding(
                      padding: const EdgeInsets.only(right: 16),
                      child: Center(
                        child: Text(
                          '$completedCount/${rows.length}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ]
                  : null,
        ),
        body:
            showingRun
                ? _buildRunView(rows, runningCount, completedCount)
                : _buildPickerBody(scheme),
        bottomNavigationBar:
            showingRun
                ? _buildRunBottomBar(rows)
                : _buildPickerBottomBar(scheme),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Picker (selection grid)
  // ---------------------------------------------------------------------------

  Widget _buildPickerBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Gallery unavailable',
        message: _error!,
        action: FilledButton(
          onPressed: _requestAndLoad,
          child: const Text('Try again'),
        ),
      );
    }
    final permission = _permission;
    if (permission != PermissionState.authorized &&
        permission != PermissionState.limited) {
      return EmptyState(
        icon: Icons.photo_library_outlined,
        title: 'Gallery access needed',
        message:
            'Vault Gallery needs access to your photos and videos so you '
            'can choose items to import. Originals stay on the device until '
            'you approve deleting them.',
        action: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              onPressed: _requestAndLoad,
              child: const Text('Allow access'),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () async {
                await ref
                    .read(appControllerProvider.notifier)
                    .runWithSystemDialog(() => PhotoManager.openSetting());
              },
              child: const Text('Open system settings'),
            ),
          ],
        ),
      );
    }
    if (_assets.isEmpty) {
      return const EmptyState(
        icon: Icons.photo_outlined,
        title: 'Nothing to import',
        message: 'No photos or videos were found in the device gallery.',
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.pixels >
            notification.metrics.maxScrollExtent - 600) {
          _loadNextPage(_sessionToken);
        }
        return false;
      },
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
        ),
        itemCount: _assets.length + (_loadingMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= _assets.length) {
            return const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          final asset = _assets[index];
          final order = _selected.toList().indexOf(asset.id);
          return _PickTile(
            asset: asset,
            thumbnail: _thumbnailFor(asset),
            selectionOrder: order >= 0 ? order + 1 : null,
            enabled: !_running,
            onTap: () => _toggle(asset),
          );
        },
      ),
    );
  }

  Widget _buildPickerBottomBar(ColorScheme scheme) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        decoration: const BoxDecoration(
          color: Color(0xFF0F1317),
          border: Border(top: BorderSide(color: Color(0xFF1E262D))),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Delete originals after import',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _deleteOriginals
                            ? 'One Android confirmation deletes all originals in '
                                'the batch after their copies are verified. '
                                'Choice remembered for this vault.'
                            : 'Originals stay in your gallery. Copies are '
                                'encrypted and verified. Choice remembered '
                                'for this vault.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Switch(
                  value: _deleteOriginals,
                  onChanged: _running ? null : _setDeleteOriginals,
                ),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _selected.isEmpty ? null : _startImport,
              icon: const Icon(Icons.lock_outline_rounded, size: 19),
              label: Text(
                _selected.isEmpty
                    ? 'Select items to import'
                    : 'Import ${_selected.length} item${_selected.length == 1 ? '' : 's'}',
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Run view (per-item progress / results)
  // ---------------------------------------------------------------------------

  Widget _buildRunView(
    List<_ImportRow> rows,
    int runningCount,
    int completedCount,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final total = rows.length;
    final progress = total == 0 ? 0.0 : completedCount / total;

    return Column(
      children: [
        if (_running)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    backgroundColor: scheme.surfaceContainerHighest,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _cancelRequested
                      ? 'Cancelling after the current item…'
                      : 'Importing ${completedCount + runningCount} of $total…',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          )
        else
          _buildSummaryBanner(rows),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            itemCount: rows.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final row = rows[index];
              return _ImportRowTile(
                row: row,
                onRetry: _running ? null : () => _retryRow(index),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSummaryBanner(List<_ImportRow> rows) {
    final scheme = Theme.of(context).colorScheme;
    int count(_RowStatus s) => rows.where((r) => r.status == s).length;
    final deleted = count(_RowStatus.done);
    final kept = count(_RowStatus.kept);
    final duplicates = count(_RowStatus.duplicate);
    final failed = count(_RowStatus.failed);
    final cancelled = count(_RowStatus.cancelled);
    final imported = deleted + kept;
    final parts = <String>[
      'Imported $imported item${imported == 1 ? '' : 's'}',
      'originals deleted: $deleted',
      'kept: $kept',
      if (duplicates > 0) 'duplicates skipped: $duplicates',
      if (failed > 0) 'failed: $failed',
      if (cancelled > 0) 'cancelled: $cancelled',
    ];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            failed > 0 || cancelled > 0
                ? Icons.info_outline_rounded
                : Icons.check_circle_outline_rounded,
            size: 18,
            color:
                failed > 0
                    ? scheme.error
                    : cancelled > 0
                    ? scheme.secondary
                    : scheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${parts.join(' · ')}.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRunBottomBar(List<_ImportRow> rows) {
    final scheme = Theme.of(context).colorScheme;
    final retryable =
        rows
            .where(
              (r) =>
                  r.status == _RowStatus.failed ||
                  r.status == _RowStatus.cancelled,
            )
            .length;
    final compactButtonStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    );
    final compactFilledStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    );

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: const BoxDecoration(
          color: Color(0xFF0F1317),
          border: Border(top: BorderSide(color: Color(0xFF1E262D))),
        ),
        child:
            _running
                ? Row(
                  children: [
                    Expanded(
                      child: Text(
                        _cancelRequested
                            ? 'Stopping after this item…'
                            : 'Keep this screen open while originals are verified and deleted.',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      style: compactButtonStyle,
                      onPressed: _cancelRequested ? null : _cancelImport,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      label: Text(_cancelRequested ? 'Cancelling…' : 'Cancel'),
                    ),
                  ],
                )
                : Row(
                  children: [
                    if (retryable > 0) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          style: compactButtonStyle,
                          onPressed: _retryFailed,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: Text('Retry failed ($retryable)'),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: OutlinedButton.icon(
                        style: compactButtonStyle,
                        onPressed: _backToPicker,
                        icon: const Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 18,
                        ),
                        label: const Text('Import more'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        style: compactFilledStyle,
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: const Text('Done'),
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}

class _ImportRowTile extends StatelessWidget {
  final _ImportRow row;
  final VoidCallback? onRetry;

  const _ImportRowTile({required this.row, required this.onRetry});

  String get _title {
    final title = row.asset.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    return row.asset.type == AssetType.video ? 'Video' : 'Photo';
  }

  String get _statusText {
    switch (row.status) {
      case _RowStatus.queued:
        return 'Queued';
      case _RowStatus.running:
        switch (row.stage) {
          case ImportStage.verifying:
            return 'Verifying copy…';
          case ImportStage.deletingOriginal:
            return 'Waiting for delete confirmation…';
          case ImportStage.copying:
          default:
            return 'Encrypting…';
        }
      case _RowStatus.verified:
        return 'Verified — waiting to delete original';
      case _RowStatus.done:
        return 'Original deleted';
      case _RowStatus.kept:
        return 'Original kept';
      case _RowStatus.duplicate:
        return 'Duplicate — skipped';
      case _RowStatus.failed:
        return 'Failed${row.error == null || row.error!.isEmpty ? '' : ' — ${row.error}'}';
      case _RowStatus.cancelled:
        return 'Cancelled';
    }
  }

  Color _statusColor(ColorScheme scheme) {
    switch (row.status) {
      case _RowStatus.done:
      case _RowStatus.kept:
      case _RowStatus.verified:
        return scheme.primary;
      case _RowStatus.failed:
        return scheme.error;
      case _RowStatus.duplicate:
      case _RowStatus.cancelled:
      case _RowStatus.queued:
        return scheme.onSurfaceVariant;
      case _RowStatus.running:
        return scheme.secondary;
    }
  }

  IconData? _statusIcon() {
    switch (row.status) {
      case _RowStatus.queued:
        return Icons.radio_button_unchecked_rounded;
      case _RowStatus.running:
        return null;
      case _RowStatus.verified:
        return Icons.verified_rounded;
      case _RowStatus.done:
        return Icons.check_circle_rounded;
      case _RowStatus.kept:
        return Icons.bookmark_added_rounded;
      case _RowStatus.duplicate:
        return Icons.copy_all_rounded;
      case _RowStatus.failed:
        return Icons.error_outline_rounded;
      case _RowStatus.cancelled:
        return Icons.cancel_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _statusColor(scheme);
    final isRetryable =
        row.status == _RowStatus.failed || row.status == _RowStatus.cancelled;
    final icon = _statusIcon();

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border:
            row.status == _RowStatus.running
                ? Border.all(color: scheme.secondary.withValues(alpha: 0.5))
                : null,
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 48,
              height: 48,
              child: FutureBuilder<Uint8List?>(
                future: row.thumbnail,
                builder: (context, snapshot) {
                  final bytes = snapshot.data;
                  if (bytes == null) {
                    return Container(
                      color: scheme.surfaceContainerHigh,
                      child: Icon(
                        row.asset.type == AssetType.video
                            ? Icons.movie_outlined
                            : Icons.image_outlined,
                        size: 22,
                        color: scheme.onSurfaceVariant,
                      ),
                    );
                  }
                  return Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _statusText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (row.status == _RowStatus.running)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            )
          else if (isRetryable)
            IconButton(
              tooltip: 'Retry',
              icon: Icon(Icons.refresh_rounded, color: scheme.primary),
              onPressed: onRetry,
            )
          else
            Icon(icon ?? Icons.circle, color: color, size: 24),
        ],
      ),
    );
  }
}

class _PickTile extends StatelessWidget {
  final AssetEntity asset;
  final Future<Uint8List?> thumbnail;
  final int? selectionOrder;
  final bool enabled;
  final VoidCallback onTap;

  const _PickTile({
    required this.asset,
    required this.thumbnail,
    required this.selectionOrder,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = selectionOrder != null;
    final label =
        asset.title?.trim().isNotEmpty == true
            ? asset.title!.trim()
            : (asset.type == AssetType.video ? 'Video' : 'Photo');
    return Semantics(
      label: label,
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(color: scheme.surfaceContainerHigh),
              FutureBuilder<Uint8List?>(
                future: thumbnail,
                builder: (context, snapshot) {
                  final bytes = snapshot.data;
                  if (bytes == null) {
                    return Icon(
                      asset.type == AssetType.video
                          ? Icons.movie_outlined
                          : Icons.image_outlined,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                    );
                  }
                  return Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  );
                },
              ),
              if (asset.type == AssetType.video)
                const Positioned(
                  left: 6,
                  bottom: 6,
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    size: 20,
                    color: Colors.white70,
                  ),
                ),
              if (selected)
                Positioned.fill(
                  child: Container(color: const Color(0x557ED9B6)),
                ),
              Positioned(
                right: 6,
                top: 6,
                child: Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? scheme.primary : const Color(0x66000000),
                    border: Border.all(
                      color: selected ? scheme.primary : Colors.white70,
                      width: 1.6,
                    ),
                  ),
                  child:
                      selected
                          ? Text(
                            '$selectionOrder',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: scheme.onPrimary,
                            ),
                          )
                          : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
