import 'dart:typed_data';

/// Kind of item stored in the vault.
enum ItemKind {
  photo,
  video,
  note;

  String get dbValue => name;

  static ItemKind fromDb(String value) {
    for (final k in ItemKind.values) {
      if (k.name == value) return k;
    }
    throw ArgumentError('Unknown item kind: $value');
  }
}

/// An item in the vault (photo, video, or note).
class VaultItem {
  final String id;
  final ItemKind kind;
  final String title;
  final String? mimeType;
  final int sizeBytes;
  final Uint8List sha256;
  final int? width;
  final int? height;
  final int? durationMs;
  final int? takenAtMs;
  final int importedAtMs;
  final bool isFavorite;
  final int? trashedAtMs;
  final Uint8List fileKeyWrapped;
  final String blobFile;
  final String? thumbFile;
  final bool pinned;
  final int? updatedAtMs;

  const VaultItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.mimeType,
    required this.sizeBytes,
    required this.sha256,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.takenAtMs,
    required this.importedAtMs,
    required this.isFavorite,
    required this.trashedAtMs,
    required this.fileKeyWrapped,
    required this.blobFile,
    required this.thumbFile,
    this.pinned = false,
    this.updatedAtMs,
  });

  bool get isTrashed => trashedAtMs != null;
  bool get isActive => trashedAtMs == null;

  /// Timestamp used for timeline grouping/sorting.
  int get sortTimeMs => takenAtMs ?? importedAtMs;

  /// Last edit time for notes, falling back to import time.
  int get updatedAtOrImportedMs => updatedAtMs ?? importedAtMs;

  VaultItem copyWith({
    String? title,
    String? mimeType,
    int? sizeBytes,
    Uint8List? sha256,
    int? width,
    int? height,
    int? durationMs,
    int? takenAtMs,
    int? importedAtMs,
    bool? isFavorite,
    int? trashedAtMs,
    bool clearTrashedAt = false,
    Uint8List? fileKeyWrapped,
    String? blobFile,
    String? thumbFile,
    bool clearThumbFile = false,
    bool? pinned,
    int? updatedAtMs,
  }) {
    return VaultItem(
      id: id,
      kind: kind,
      title: title ?? this.title,
      mimeType: mimeType ?? this.mimeType,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      sha256: sha256 ?? this.sha256,
      width: width ?? this.width,
      height: height ?? this.height,
      durationMs: durationMs ?? this.durationMs,
      takenAtMs: takenAtMs ?? this.takenAtMs,
      importedAtMs: importedAtMs ?? this.importedAtMs,
      isFavorite: isFavorite ?? this.isFavorite,
      trashedAtMs: clearTrashedAt ? null : (trashedAtMs ?? this.trashedAtMs),
      fileKeyWrapped: fileKeyWrapped ?? this.fileKeyWrapped,
      blobFile: blobFile ?? this.blobFile,
      thumbFile: clearThumbFile ? null : (thumbFile ?? this.thumbFile),
      pinned: pinned ?? this.pinned,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }
}

class Album {
  final String id;
  final String name;
  final String? coverItemId;
  final int createdAtMs;
  final int updatedAtMs;

  const Album({
    required this.id,
    required this.name,
    required this.coverItemId,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  Album copyWith({
    String? name,
    String? coverItemId,
    bool clearCover = false,
    int? updatedAtMs,
  }) {
    return Album(
      id: id,
      name: name ?? this.name,
      coverItemId: clearCover ? null : (coverItemId ?? this.coverItemId),
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }
}

/// Persistent import journal states.
enum ImportJobState {
  pending('PENDING'),
  copied('COPIED'),
  verified('VERIFIED'),
  deleteRequested('DELETE_REQUESTED'),
  done('DONE'),
  kept('KEPT'),
  skipped('SKIPPED'),
  failed('FAILED');

  const ImportJobState(this.dbValue);
  final String dbValue;

  bool get isTerminal =>
      this == ImportJobState.done ||
      this == ImportJobState.kept ||
      this == ImportJobState.skipped ||
      this == ImportJobState.failed;

  static ImportJobState fromDb(String value) {
    for (final s in ImportJobState.values) {
      if (s.dbValue == value) return s;
    }
    throw ArgumentError('Unknown import job state: $value');
  }
}

class ImportJob {
  final String id;
  final String sourceMediaId;
  final String? itemId;
  final ImportJobState state;
  final int attempts;
  final int? sourceSize;
  final int? sourceModifiedAtMs;
  final String? lastError;
  final int createdAtMs;
  final int updatedAtMs;

  const ImportJob({
    required this.id,
    required this.sourceMediaId,
    required this.itemId,
    required this.state,
    required this.attempts,
    required this.sourceSize,
    required this.sourceModifiedAtMs,
    required this.lastError,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  ImportJob copyWith({
    String? itemId,
    bool clearItemId = false,
    ImportJobState? state,
    int? attempts,
    int? sourceSize,
    int? sourceModifiedAtMs,
    String? lastError,
    bool clearLastError = false,
    int? updatedAtMs,
  }) {
    return ImportJob(
      id: id,
      sourceMediaId: sourceMediaId,
      itemId: clearItemId ? null : (itemId ?? this.itemId),
      state: state ?? this.state,
      attempts: attempts ?? this.attempts,
      sourceSize: sourceSize ?? this.sourceSize,
      sourceModifiedAtMs: sourceModifiedAtMs ?? this.sourceModifiedAtMs,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }
}

/// A photo/video discovered on the device.
class SourceAsset {
  final String id;
  final ItemKind kind;
  final String title;
  final String? mimeType;
  final int width;
  final int height;
  final int? durationMs;
  final int sizeBytes;
  final int? takenAtMs;
  final int? modifiedAtMs;

  const SourceAsset({
    required this.id,
    required this.kind,
    required this.title,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.sizeBytes,
    required this.takenAtMs,
    required this.modifiedAtMs,
  });

  bool get isVideo => kind == ItemKind.video;
}

/// Result of asking the device to delete an original from shared storage.
enum DeleteOutcome {
  /// Original was deleted.
  deleted,

  /// The user declined the system confirmation dialog.
  denied,

  /// The original is already gone.
  sourceMissing,

  /// The MediaStore entry no longer matches what we imported.
  mismatch,

  /// The request failed for another reason.
  error,
}

/// Result of an import job run or resume step.
class ImportOutcome {
  final String jobId;
  final String? itemId;
  final ImportJobState state;
  final String? error;

  const ImportOutcome({
    required this.jobId,
    required this.itemId,
    required this.state,
    this.error,
  });

  bool get isSuccess =>
      state == ImportJobState.done ||
      state == ImportJobState.kept ||
      state == ImportJobState.skipped;
}

/// Coarse progress stages reported by the import pipeline for per-item UI.
enum ImportStage { copying, verifying, deletingOriginal }
