import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import '../core/crypto/item_key_codec.dart';
import '../core/crypto/secure_bytes.dart';
import '../data/blob_store.dart';
import 'media_source.dart';
import 'models.dart';
import 'repositories.dart';

class _DeleteCandidate {
  final ImportJob job;
  final SourceAsset asset;

  const _DeleteCandidate({required this.job, required this.asset});
}

/// Journaled import pipeline: encrypt -> persist -> verify -> delete original.
///
/// Crash-safe ordering:
///   1. job PENDING committed
///   2. encrypted blobs written to `.part` and renamed into place
///   3. item row + job COPIED committed in one transaction
///   4. full read-back decrypt + SHA-256 verification -> job VERIFIED
///   5. identity re-check + delete request -> job DELETE_REQUESTED
///   6. DONE (original gone) or KEPT (original retained) or FAILED (copy error)
///
/// Batch callers use [importAssetPrepared] for each item (leaving its job
/// VERIFIED) and then [deleteOriginalsBatch] once, so Android shows a single
/// delete confirmation for the whole batch.
class ImportService {
  /// Vault setting remembering whether batch imports delete originals.
  /// `'false'` keeps originals; anything else (default) deletes them.
  static const String deleteOriginalsSettingKey = 'import_delete_originals';

  final VaultRepository repository;
  final BlobStore blobStore;
  final SecretKey wrapKey;
  final Uint8List vaultId;
  final MediaSource mediaSource;
  final String Function() newId;
  final DateTime Function() clock;

  ImportService({
    required this.repository,
    required this.blobStore,
    required this.wrapKey,
    required this.vaultId,
    required this.mediaSource,
    String Function()? newId,
    DateTime Function()? clock,
  }) : newId = newId ?? const Uuid().v4,
       clock = clock ?? DateTime.now;

  int get _nowMs => clock().millisecondsSinceEpoch;

  /// Imports one gallery asset end to end (including deleting the original).
  ///
  /// Files whose plaintext SHA-256 already exists in the vault are skipped (the
  /// existing copy is kept, the original is left untouched) with state
  /// `SKIPPED`.
  Future<ImportOutcome> importAsset(
    SourceAsset asset, {
    void Function(ImportStage stage)? onStage,
  }) async {
    final prepared = await importAssetPrepared(
      asset,
      keepOriginal: false,
      onStage: onStage,
    );
    if (prepared.state != ImportJobState.verified) return prepared;
    final outcomes = await deleteOriginalsBatch([
      prepared,
    ], onDeletingOriginal: (_) => onStage?.call(ImportStage.deletingOriginal));
    return outcomes.single;
  }

  /// Encrypts, stores, and verifies one asset without requesting deletion yet.
  ///
  /// When [keepOriginal] is true the job finishes as `KEPT` and the original
  /// is left alone (no system dialog). Otherwise the job stays `VERIFIED` and
  /// the returned outcome can be passed to [deleteOriginalsBatch] together
  /// with the rest of a batch.
  Future<ImportOutcome> importAssetPrepared(
    SourceAsset asset, {
    required bool keepOriginal,
    void Function(ImportStage stage)? onStage,
  }) async {
    final now = _nowMs;
    final job = ImportJob(
      id: newId(),
      sourceMediaId: asset.id,
      itemId: null,
      state: ImportJobState.pending,
      attempts: 0,
      sourceSize: asset.sizeBytes,
      sourceModifiedAtMs: asset.modifiedAtMs,
      lastError: null,
      createdAtMs: now,
      updatedAtMs: now,
    );
    await repository.insertImportJob(job);
    return _copyAndVerify(job, asset, onStage, keepOriginal: keepOriginal);
  }

  /// Resumes all non-terminal jobs after unlock/relaunch.
  ///
  /// Deletion requests for all jobs that end up verified are grouped into a
  /// single [MediaSource.requestDeletionBatch] call (one system dialog). When
  /// the remembered import preference is "keep originals", newly verified
  /// copies finish as `KEPT` instead of requesting deletion.
  Future<List<ImportOutcome>> resumeOpenJobs() async {
    final jobs = await repository.listOpenImportJobs();
    if (jobs.isEmpty) return const [];

    var deleteOriginals = true;
    try {
      final raw = await repository.getSetting(deleteOriginalsSettingKey);
      if (raw == 'false') deleteOriginals = false;
    } catch (_) {
      // Default to the existing behavior.
    }

    final outcomes = <String, ImportOutcome>{};
    final toDelete = <ImportOutcome>[];
    for (final job in jobs) {
      try {
        switch (job.state) {
          case ImportJobState.pending:
            SourceAsset? asset;
            try {
              asset = await mediaSource.getAsset(job.sourceMediaId);
            } catch (_) {
              asset = null;
            }
            if (asset == null) {
              outcomes[job.id] = await _fail(
                job,
                'Original is no longer available',
              );
            } else {
              final outcome = await _copyAndVerify(
                job,
                asset,
                null,
                keepOriginal: !deleteOriginals,
              );
              outcomes[job.id] = outcome;
              if (outcome.state == ImportJobState.verified) {
                toDelete.add(outcome);
              }
            }
          case ImportJobState.copied:
            final itemId = job.itemId;
            if (itemId == null) {
              outcomes[job.id] = await _fail(
                job,
                'Import record is incomplete',
              );
            } else {
              final item = await repository.getItem(itemId);
              if (item == null) {
                outcomes[job.id] = await _fail(
                  job,
                  'Imported copy is missing',
                  clearItemId: true,
                );
              } else {
                final outcome = await _verifyAndFinish(
                  job,
                  item,
                  null,
                  keepOriginal: !deleteOriginals,
                );
                outcomes[job.id] = outcome;
                if (outcome.state == ImportJobState.verified) {
                  toDelete.add(outcome);
                }
              }
            }
          case ImportJobState.verified:
          case ImportJobState.deleteRequested:
            toDelete.add(
              ImportOutcome(
                jobId: job.id,
                itemId: job.itemId,
                state: job.state,
                error: job.lastError,
              ),
            );
          case ImportJobState.done:
          case ImportJobState.kept:
          case ImportJobState.skipped:
          case ImportJobState.failed:
            // listOpenImportJobs excludes terminal jobs; defensive only.
            break;
        }
      } catch (e) {
        outcomes[job.id] = await _fail(job, 'Resume failed: ${_describe(e)}');
      }
    }

    if (toDelete.isNotEmpty) {
      try {
        final results = await deleteOriginalsBatch(toDelete);
        for (final result in results) {
          outcomes[result.jobId] = result;
        }
      } catch (e) {
        for (final entry in toDelete) {
          if (outcomes.containsKey(entry.jobId)) continue;
          final job = await repository.getImportJob(entry.jobId);
          if (job != null) {
            outcomes[entry.jobId] = await _fail(
              job,
              'Resume failed: ${_describe(e)}',
            );
          }
        }
      }
    }

    return [
      for (final job in jobs)
        outcomes[job.id] ??
            ImportOutcome(
              jobId: job.id,
              itemId: job.itemId,
              state: job.state,
              error: job.lastError,
            ),
    ];
  }

  Future<ImportOutcome> _copyAndVerify(
    ImportJob job,
    SourceAsset asset,
    void Function(ImportStage stage)? onStage, {
    required bool keepOriginal,
  }) async {
    final currentJob = job.copyWith(
      attempts: job.attempts + 1,
      state: ImportJobState.pending,
      clearLastError: true,
      updatedAtMs: _nowMs,
    );
    await repository.updateImportJob(currentJob);
    onStage?.call(ImportStage.copying);

    final itemId = newId();
    final itemKey = randomBytes(32);
    String? blobFile;
    String? thumbFile;
    try {
      File? sourceFile;
      try {
        sourceFile = await mediaSource.getOriginalFile(asset);
      } catch (_) {
        return _fail(currentJob, 'Could not read original');
      }
      if (sourceFile == null || !await sourceFile.exists()) {
        return _fail(currentJob, 'Original file is no longer available');
      }

      final Uint8List wrappedKey;
      try {
        wrappedKey = await ItemKeyCodec.wrap(
          itemKey: itemKey,
          wrapKey: wrapKey,
          vaultId: vaultId,
          itemId: itemId,
        );
      } catch (_) {
        return _fail(currentJob, 'Could not protect item key');
      }

      final BlobWriteResult originalWrite;
      try {
        originalWrite = await blobStore.writeOriginalFile(
          source: sourceFile,
          itemKey: itemKey,
        );
      } catch (_) {
        return _fail(currentJob, 'Could not encrypt original');
      }
      blobFile = originalWrite.fileName;

      // Duplicate detection by plaintext SHA-256: never store the same content
      // twice and never delete the original of a duplicate. The freshly
      // encrypted copy is discarded and the job records SKIPPED.
      VaultItem? existing;
      try {
        existing = await repository.findItemBySha256(originalWrite.sha256);
      } catch (_) {
        existing = null;
      }
      if (existing != null) {
        await _safeDelete(blobFile, isThumb: false);
        blobFile = null;
        return _finish(
          currentJob.copyWith(itemId: existing.id),
          ImportJobState.skipped,
          lastError: 'Already in vault',
        );
      }

      // Thumbnails are optional: a missing/failed thumbnail never fails import.
      try {
        final thumbBytes = await mediaSource.getThumbnail(asset);
        if (thumbBytes != null && thumbBytes.isNotEmpty) {
          final thumbWrite = await blobStore.writeEncryptedBytes(
            plaintext: thumbBytes,
            itemKey: itemKey,
            isThumb: true,
          );
          thumbFile = thumbWrite.fileName;
        }
      } catch (_) {
        thumbFile = null;
      }

      final now = _nowMs;
      final title =
          asset.title.trim().isEmpty
              ? (asset.kind == ItemKind.video ? 'Video' : 'Photo')
              : asset.title.trim();
      final item = VaultItem(
        id: itemId,
        kind: asset.kind,
        title: title,
        mimeType: asset.mimeType,
        sizeBytes: originalWrite.plaintextLength,
        sha256: originalWrite.sha256,
        width: asset.width,
        height: asset.height,
        durationMs: asset.kind == ItemKind.video ? asset.durationMs : null,
        takenAtMs: asset.takenAtMs,
        importedAtMs: now,
        isFavorite: false,
        trashedAtMs: null,
        fileKeyWrapped: wrappedKey,
        blobFile: blobFile,
        thumbFile: thumbFile,
      );
      final copiedJob = currentJob.copyWith(
        itemId: itemId,
        state: ImportJobState.copied,
        clearLastError: true,
        updatedAtMs: now,
      );

      try {
        await repository.transaction(() async {
          await repository.insertItem(item);
          await repository.updateImportJob(copiedJob);
        });
      } catch (_) {
        await _safeDelete(blobFile, isThumb: false);
        blobFile = null;
        if (thumbFile != null) {
          await _safeDelete(thumbFile, isThumb: true);
          thumbFile = null;
        }
        return _fail(currentJob, 'Could not save imported item');
      }

      // Row committed; verification owns cleanup from here.
      return _verifyAndFinish(
        copiedJob,
        item,
        onStage,
        keepOriginal: keepOriginal,
      );
    } finally {
      wipeBytes(itemKey);
    }
  }

  Future<ImportOutcome> _verifyAndFinish(
    ImportJob copiedJob,
    VaultItem item,
    void Function(ImportStage stage)? onStage, {
    required bool keepOriginal,
  }) async {
    onStage?.call(ImportStage.verifying);
    try {
      await blobStore.verifyOriginal(item);
    } catch (e) {
      // Copy is corrupt or unreadable: remove it (key first) and keep the
      // original untouched.
      await _shredItem(item);
      return _fail(
        copiedJob.copyWith(itemId: item.id),
        'Verification failed: ${_describe(e)}',
        clearItemId: true,
      );
    }

    final verifiedJob = copiedJob.copyWith(
      state: ImportJobState.verified,
      clearLastError: true,
      updatedAtMs: _nowMs,
    );
    await repository.updateImportJob(verifiedJob);
    if (keepOriginal) {
      return _finish(verifiedJob, ImportJobState.kept);
    }
    return ImportOutcome(
      jobId: verifiedJob.id,
      itemId: verifiedJob.itemId,
      state: ImportJobState.verified,
    );
  }

  /// Requests deletion of the originals for verified jobs in one platform call.
  ///
  /// [prepared] entries must refer to jobs in VERIFIED or DELETE_REQUESTED
  /// state. The returned list has one outcome per input entry, in the same
  /// order. Items whose original already vanished end DONE; changed originals
  /// and declined/failed requests end KEPT with the copy preserved.
  Future<List<ImportOutcome>> deleteOriginalsBatch(
    List<ImportOutcome> prepared, {
    void Function(String jobId)? onDeletingOriginal,
  }) async {
    final outcomes = <String, ImportOutcome>{};
    final candidates = <_DeleteCandidate>[];

    for (final entry in prepared) {
      final job = await repository.getImportJob(entry.jobId);
      if (job == null) {
        outcomes[entry.jobId] = ImportOutcome(
          jobId: entry.jobId,
          itemId: entry.itemId,
          state: ImportJobState.failed,
          error: 'Import record is missing',
        );
        continue;
      }
      if (job.state != ImportJobState.verified &&
          job.state != ImportJobState.deleteRequested) {
        outcomes[job.id] = ImportOutcome(
          jobId: job.id,
          itemId: job.itemId,
          state: job.state,
          error: job.lastError,
        );
        continue;
      }
      final itemId = job.itemId;
      if (itemId == null) {
        outcomes[job.id] = await _fail(
          job,
          'Import record is incomplete',
          clearItemId: true,
        );
        continue;
      }
      final item = await repository.getItem(itemId);
      if (item == null) {
        outcomes[job.id] = await _fail(job, 'Imported copy is missing');
        continue;
      }

      SourceAsset? current;
      try {
        current = await mediaSource.getAsset(job.sourceMediaId);
      } catch (_) {
        current = null;
      }
      if (current == null) {
        // Original already gone (deleted before, or the dialog completed while
        // the app was killed).
        outcomes[job.id] = await _finish(job, ImportJobState.done);
        continue;
      }
      if (!_sameIdentity(job, current)) {
        outcomes[job.id] = await _finish(
          job,
          ImportJobState.kept,
          lastError: 'Original changed since import; not deleted',
        );
        continue;
      }
      candidates.add(_DeleteCandidate(job: job, asset: current));
    }

    if (candidates.isNotEmpty) {
      final requested = <_DeleteCandidate>[];
      for (final candidate in candidates) {
        final job = candidate.job.copyWith(
          state: ImportJobState.deleteRequested,
          clearLastError: true,
          updatedAtMs: _nowMs,
        );
        await repository.updateImportJob(job);
        requested.add(_DeleteCandidate(job: job, asset: candidate.asset));
      }
      for (final candidate in requested) {
        onDeletingOriginal?.call(candidate.job.id);
      }

      Map<String, DeleteOutcome> results;
      try {
        results = await mediaSource.requestDeletionBatch([
          for (final candidate in requested) candidate.asset,
        ]);
      } catch (_) {
        results = const {};
      }

      for (final candidate in requested) {
        final result = results[candidate.asset.id] ?? DeleteOutcome.error;
        outcomes[candidate.job.id] = await _finishDeletion(
          candidate.job,
          result,
        );
      }
    }

    return [
      for (final entry in prepared)
        outcomes[entry.jobId] ??
            ImportOutcome(
              jobId: entry.jobId,
              itemId: entry.itemId,
              state: ImportJobState.failed,
              error: 'Import record is missing',
            ),
    ];
  }

  Future<ImportOutcome> _finishDeletion(ImportJob job, DeleteOutcome outcome) {
    switch (outcome) {
      case DeleteOutcome.deleted:
      case DeleteOutcome.sourceMissing:
        return _finish(job, ImportJobState.done);
      case DeleteOutcome.denied:
        return _finish(
          job,
          ImportJobState.kept,
          lastError: 'Deletion was declined',
        );
      case DeleteOutcome.mismatch:
        return _finish(
          job,
          ImportJobState.kept,
          lastError: 'Original changed since import; not deleted',
        );
      case DeleteOutcome.error:
        return _finish(
          job,
          ImportJobState.kept,
          lastError: 'Could not delete original',
        );
    }
  }

  bool _sameIdentity(ImportJob job, SourceAsset current) {
    if (job.sourceSize != null && job.sourceSize != current.sizeBytes) {
      return false;
    }
    if (job.sourceModifiedAtMs != null &&
        current.modifiedAtMs != null &&
        job.sourceModifiedAtMs != current.modifiedAtMs) {
      return false;
    }
    return true;
  }

  Future<void> _shredItem(VaultItem item) async {
    try {
      await repository.deleteItemRow(item.id);
    } catch (_) {
      // Still attempt to remove files below; orphan sweep is the backstop.
    }
    await _safeDelete(item.blobFile, isThumb: false);
    if (item.thumbFile != null) {
      await _safeDelete(item.thumbFile!, isThumb: true);
    }
    try {
      await repository.compactAfterDelete();
    } catch (_) {
      // Best effort.
    }
  }

  Future<void> _safeDelete(String fileName, {required bool isThumb}) async {
    try {
      await blobStore.deleteBlob(fileName, isThumb: isThumb);
    } catch (_) {
      // Best effort.
    }
  }

  Future<ImportOutcome> _fail(
    ImportJob job,
    String message, {
    bool clearItemId = false,
  }) {
    return _finish(
      job,
      ImportJobState.failed,
      lastError: message,
      clearItemId: clearItemId,
    );
  }

  Future<ImportOutcome> _finish(
    ImportJob job,
    ImportJobState state, {
    String? lastError,
    bool clearItemId = false,
  }) async {
    final updated = job.copyWith(
      state: state,
      lastError: lastError,
      clearLastError: lastError == null,
      clearItemId: clearItemId,
      updatedAtMs: _nowMs,
    );
    try {
      await repository.updateImportJob(updated);
    } catch (_) {
      // Journal write failure should not hide the outcome.
    }
    return ImportOutcome(
      jobId: updated.id,
      itemId: updated.itemId,
      state: updated.state,
      error: updated.lastError,
    );
  }

  String _describe(Object error) {
    if (error is FileSystemException) {
      return error.osError?.message ?? 'file error';
    }
    final text = error.toString();
    return text.length > 160 ? '${text.substring(0, 160)}...' : text;
  }
}
