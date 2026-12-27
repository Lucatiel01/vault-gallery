import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/export_service.dart';
import '../../domain/models.dart';
import 'common.dart';

/// Confirms the plaintext-export warning, shows a progress dialog while the
/// item is decrypted/exported via SAF, and reports the result.
Future<void> exportDecryptedItemFlow(
  BuildContext context,
  WidgetRef ref,
  VaultItem item,
) async {
  final confirmed = await showConfirmDialog(
    context,
    title: 'Export decrypted copy?',
    message:
        'This saves an unencrypted copy of “${item.title}” outside Vault '
        'Gallery. Anyone with access to that file can open it. The vault copy '
        'stays encrypted.',
    confirmLabel: 'Choose location',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;
  final navigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  var dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder:
        (_) => const PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
                SizedBox(width: 16),
                Expanded(child: Text('Preparing decrypted copy…')),
              ],
            ),
          ),
        ),
  ).then((_) => dialogOpen = false);

  final outcome = await ref
      .read(appControllerProvider.notifier)
      .exportDecryptedItem(item.id);
  if (dialogOpen && navigator.mounted) navigator.pop();
  switch (outcome) {
    case ExportOutcome.saved:
      messenger.showSnackBar(
        const SnackBar(content: Text('Decrypted copy saved.')),
      );
      break;
    case ExportOutcome.cancelled:
      break;
    case ExportOutcome.failed:
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Could not export a decrypted copy. Check free storage and try again.',
          ),
        ),
      );
      break;
  }
}
