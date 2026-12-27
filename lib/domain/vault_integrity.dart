import 'dart:io';

import '../data/blob_store.dart';
import 'repositories.dart';

class IntegrityIssue {
  final String itemId;
  final String title;
  final List<String> reasons;

  const IntegrityIssue({
    required this.itemId,
    required this.title,
    required this.reasons,
  });
}

class IntegrityReport {
  final int checkedItems;
  final int verifiedOriginals;
  final int verifiedThumbnails;
  final List<IntegrityIssue> issues;

  const IntegrityReport({
    required this.checkedItems,
    required this.verifiedOriginals,
    required this.verifiedThumbnails,
    required this.issues,
  });

  bool get isClean => issues.isEmpty;
}

/// Re-decrypts and hashes every original blob (and decrypts every thumbnail)
/// for both active and trashed items. Each blob is verified in a background
/// isolate by [BlobStore]; this loop only coordinates progress and reporting.
Future<IntegrityReport> verifyVaultIntegrity({
  required VaultRepository repository,
  required BlobStore blobStore,
  void Function(int checked, int total)? onProgress,
  bool Function()? isCancelled,
}) async {
  final active = await repository.listActiveItems();
  final trashed = await repository.listTrashItems();
  final items = [...active, ...trashed];
  final issues = <IntegrityIssue>[];
  var verifiedOriginals = 0;
  var verifiedThumbnails = 0;
  var checked = 0;

  onProgress?.call(0, items.length);
  for (final item in items) {
    if (isCancelled?.call() ?? false) break;
    final reasons = <String>[];
    try {
      await blobStore.verifyOriginal(item);
      verifiedOriginals++;
    } catch (e) {
      reasons.add('Original failed: ${_shortReason(e)}');
    }
    if (item.thumbFile != null) {
      try {
        await blobStore.readBlobBytes(item: item, isThumb: true);
        verifiedThumbnails++;
      } catch (e) {
        reasons.add('Thumbnail failed: ${_shortReason(e)}');
      }
    }
    if (reasons.isNotEmpty) {
      issues.add(
        IntegrityIssue(itemId: item.id, title: item.title, reasons: reasons),
      );
    }
    checked++;
    onProgress?.call(checked, items.length);
  }

  return IntegrityReport(
    checkedItems: items.length,
    verifiedOriginals: verifiedOriginals,
    verifiedThumbnails: verifiedThumbnails,
    issues: issues,
  );
}

String _shortReason(Object error) {
  if (error is FileSystemException) {
    return 'file is missing or unreadable';
  }
  final text = error.toString().replaceFirst(RegExp(r'^\w+Exception: '), '');
  return text.length > 90 ? '${text.substring(0, 90)}…' : text;
}
