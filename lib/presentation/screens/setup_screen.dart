import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_controller.dart';
import '../../app/providers.dart';
import 'vault_creation_flow.dart';

class SetupScreen extends ConsumerWidget {
  const SetupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return VaultCreationFlow(
      title: 'Vault Gallery',
      subtitle:
          'Create a password to protect photos, videos, and notes on '
          'this device. Everything stays encrypted and offline.',
      isSetup: true,
      onContinue: (creation, password) async {
        final result = await ref
            .read(appControllerProvider.notifier)
            .unlock(password);
        if (result == UnlockResult.success) return null;
        return 'Vault created, but opening it failed. Try again, or restart '
            'the app and unlock from the lock screen.';
      },
    );
  }
}

/// Screen for creating the decoy vault from Settings. Uses the exact same
/// flow as first-run setup so both vaults are indistinguishable.
class CreateVaultScreen extends ConsumerWidget {
  const CreateVaultScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return VaultCreationFlow(
      title: 'Create a second vault',
      subtitle:
          'It gets its own password, its own recovery key, and its own '
          'separate storage. Both vaults use the same app and look identical.',
      onBack: () => Navigator.of(context).pop(false),
      onContinue: (creation, password) async {
        if (context.mounted) Navigator.of(context).pop(true);
        return null;
      },
    );
  }
}
