import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_controller.dart';
import '../../app/app_services.dart';
import '../../app/providers.dart';
import '../../core/crypto/password_policy.dart';
import '../../domain/biometric_service.dart';
import '../../domain/models.dart';
import '../../domain/storage_stats.dart';
import '../widgets/common.dart';
import 'integrity_screen.dart';
import 'setup_screen.dart';
import 'trash_screen.dart';

class SettingsTab extends ConsumerWidget {
  const SettingsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final grace = ref.watch(lockGraceProvider).valueOrNull ?? 0;
    final bioStatus = ref.watch(biometricStatusProvider).valueOrNull;
    final bioEnabled = ref.watch(biometricEnabledProvider).valueOrNull ?? false;
    final chevron = Icon(
      Icons.chevron_right_rounded,
      color: scheme.onSurfaceVariant,
    );
    final statsAsync = ref.watch(storageStatsProvider);
    final trashItems =
        ref.watch(trashItemsProvider).valueOrNull ?? const <VaultItem>[];
    final activeItems =
        ref.watch(activeItemsProvider).valueOrNull ?? const <VaultItem>[];
    final lastBackupMs =
        ref.watch(backupStatusProvider).valueOrNull?.lastBackupAtMs;
    final nowMs = ref.read(appServicesProvider).clock().millisecondsSinceEpoch;
    final backupAgeDays =
        lastBackupMs == null
            ? null
            : (nowMs - lastBackupMs) ~/ Duration.millisecondsPerDay;
    final showBackupReminder =
        activeItems.isNotEmpty &&
        (lastBackupMs == null || (backupAgeDays ?? 0) >= 30);
    final backupSubtitle =
        lastBackupMs == null
            ? 'No encrypted backup yet. The archive is verified after saving.'
            : 'Last backup: ${formatShortDate(lastBackupMs)}. Archive is verified after saving.';

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          if (showBackupReminder)
            _BackupReminderCard(
              title:
                  lastBackupMs == null
                      ? 'No encrypted backup yet'
                      : 'Last backup was $backupAgeDays day${backupAgeDays == 1 ? '' : 's'} ago',
              subtitle:
                  'If you lose this phone, only a backup can bring the '
                  'vault back. Export an encrypted .vgbackup file.',
              onBackup: () => _export(context, ref),
            ),
          const SectionHeader('Security'),
          ListTile(
            leading: const Icon(Icons.fingerprint_rounded),
            title: const Text('Biometric unlock'),
            subtitle: Text(_biometricSubtitle(bioStatus, bioEnabled)),
            trailing: Switch(
              value: bioEnabled,
              onChanged:
                  (bioStatus == BiometricStatus.available || bioEnabled)
                      ? (value) => _toggleBiometric(context, ref, value)
                      : null,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.password_rounded),
            title: const Text('Change password'),
            subtitle: const Text(
              'Re-wraps your master key. Files are not re-encrypted.',
            ),
            trailing: chevron,
            onTap:
                () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ChangePasswordScreen(),
                  ),
                ),
          ),
          ListTile(
            leading: const Icon(Icons.key_rounded),
            title: const Text('Regenerate recovery key'),
            subtitle: const Text(
              'Replaces your recovery key. The old key stops working.',
            ),
            trailing: chevron,
            onTap: () => _regenerate(context, ref),
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Auto-lock grace period'),
            subtitle: Text(_graceLabel(grace)),
            trailing: chevron,
            onTap: () => _pickGrace(context, ref, grace),
          ),
          ListTile(
            leading: const Icon(Icons.verified_user_outlined),
            title: const Text('Verify vault integrity'),
            subtitle: const Text(
              'Re-decrypt and hash every file; report damaged ones.',
            ),
            trailing: chevron,
            onTap:
                () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const IntegrityCheckScreen(),
                  ),
                ),
          ),
          const SectionHeader('Vaults'),
          ListTile(
            leading: const Icon(Icons.shield_outlined),
            title: const Text('Set up a second vault'),
            subtitle: const Text(
              'Same app, separate password, recovery key, and storage.',
            ),
            trailing: chevron,
            onTap: () async {
              final created = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => const CreateVaultScreen()),
              );
              if (created == true && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Second vault created. Lock, then unlock with its password.',
                    ),
                  ),
                );
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore_rounded),
            title: const Text('Restore from encrypted backup'),
            subtitle: const Text(
              'Adds a backup as another vault, then locks the app.',
            ),
            trailing: chevron,
            onTap: () => _restore(context, ref),
          ),
          const SectionHeader('Backup'),
          ListTile(
            leading: const Icon(Icons.archive_outlined),
            title: const Text('Export encrypted backup'),
            subtitle: Text(backupSubtitle),
            trailing: chevron,
            onTap: () => _export(context, ref),
          ),
          const SectionHeader('Storage'),
          _StorageBreakdown(statsAsync: statsAsync),
          ListTile(
            leading: Icon(
              Icons.delete_sweep_outlined,
              color:
                  trashItems.isEmpty ? scheme.onSurfaceVariant : scheme.error,
            ),
            title: const Text('Empty trash now'),
            subtitle: Text(
              trashItems.isEmpty
                  ? 'Trash is already empty.'
                  : 'Permanently delete ${trashItems.length} item'
                      '${trashItems.length == 1 ? '' : 's'} in Trash.',
            ),
            trailing: chevron,
            onTap: trashItems.isEmpty ? null : () => _emptyTrash(context, ref),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: const Text('Trash'),
            subtitle: const Text('Kept for 30 days, then permanently deleted.'),
            trailing: chevron,
            onTap:
                () => Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const TrashScreen())),
          ),
          const SectionHeader('Danger zone'),
          ListTile(
            leading: Icon(Icons.delete_forever_rounded, color: scheme.error),
            title: Text(
              'Delete this vault',
              style: TextStyle(color: scheme.error),
            ),
            subtitle: const Text(
              'Permanently erase this vault and all its data on this device.',
            ),
            trailing: chevron,
            onTap: () => _deleteVault(context, ref),
          ),
          const SectionHeader('About'),
          ListTile(
            leading: const Icon(Icons.lock_outline_rounded),
            title: const Text('Lock now'),
            trailing: chevron,
            onTap: () => ref.read(appControllerProvider.notifier).lock(),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: const Text('About Vault Gallery'),
            subtitle: const Text(
              'Version ${AppServices.appVersion} · offline, local-only vault',
            ),
            trailing: chevron,
            onTap: () => _showAbout(context),
          ),
        ],
      ),
    );
  }

  String _biometricSubtitle(BiometricStatus? status, bool enabled) {
    if (enabled) {
      return 'On — use your fingerprint to unlock this vault. Password and '
          'recovery key still work.';
    }
    switch (status) {
      case BiometricStatus.available:
        return 'Optional fingerprint unlock (one vault at a time). Password '
            'and recovery key still work.';
      case BiometricStatus.noneEnrolled:
        return 'Set up a fingerprint in system settings first.';
      case BiometricStatus.noHardware:
      case BiometricStatus.unsupported:
      case BiometricStatus.unavailable:
        return 'Not available on this device.';
      case null:
        return 'Checking availability…';
    }
  }

  Future<void> _toggleBiometric(
    BuildContext context,
    WidgetRef ref,
    bool enable,
  ) async {
    final controller = ref.read(appControllerProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    final error =
        enable
            ? await controller.enableBiometricUnlock()
            : await controller.disableBiometricUnlock();
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  String _graceLabel(int seconds) {
    switch (seconds) {
      case 0:
        return 'Immediately when the app leaves the foreground';
      case 15:
        return 'After 15 seconds';
      case 30:
        return 'After 30 seconds';
      case 60:
        return 'After 1 minute';
      default:
        return 'After $seconds seconds';
    }
  }

  Future<void> _pickGrace(
    BuildContext context,
    WidgetRef ref,
    int current,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    const options = <(int, String)>[
      (0, 'Immediately'),
      (15, 'After 15 seconds'),
      (30, 'After 30 seconds'),
      (60, 'After 1 minute'),
    ];
    final chosen = await showModalBottomSheet<int>(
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
                      const Icon(Icons.timer_outlined, size: 20),
                      const SizedBox(width: 10),
                      Text(
                        'Auto-lock when leaving the app',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final (seconds, label) in options)
                  ListTile(
                    leading: Icon(
                      seconds == current
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color:
                          seconds == current
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                    ),
                    title: Text(label),
                    subtitle:
                        seconds == 0
                            ? const Text(
                              'Lock on screen off or as soon as the app is backgrounded.',
                            )
                            : null,
                    onTap: () => Navigator.pop(ctx, seconds),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
    );
    if (chosen == null) return;
    await ref
        .read(appControllerProvider.notifier)
        .updateLockGraceSeconds(chosen);
  }

  Future<void> _regenerate(BuildContext context, WidgetRef ref) async {
    final password = await promptForPassword(
      context,
      title: 'Regenerate recovery key',
      message:
          'Enter your current vault password. Your old recovery key stops '
          'working as soon as the new one is created.',
    );
    if (password == null || password.isEmpty || !context.mounted) return;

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
                  Expanded(child: Text('Generating a new recovery key…')),
                ],
              ),
            ),
          ),
    ).then((_) => dialogOpen = false);

    final result = await ref
        .read(appControllerProvider.notifier)
        .regenerateRecoveryKey(password);
    if (dialogOpen && navigator.mounted) navigator.pop();
    if (!context.mounted) return;
    if (result.key == null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(result.error ?? 'Could not regenerate recovery key'),
        ),
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RecoveryKeyScreen(encoded: result.key!.encoded),
      ),
    );
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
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
                  Expanded(child: Text('Preparing encrypted backup…')),
                ],
              ),
            ),
          ),
    ).then((_) => dialogOpen = false);

    final outcome =
        await ref.read(appControllerProvider.notifier).exportBackup();
    if (dialogOpen && navigator.mounted) navigator.pop();
    if (!context.mounted) return;
    switch (outcome) {
      case BackupOutcome.saved:
        messenger.showSnackBar(
          const SnackBar(content: Text('Encrypted backup saved and verified.')),
        );
        break;
      case BackupOutcome.cancelled:
        break;
      case BackupOutcome.failed:
        messenger.showSnackBar(
          const SnackBar(content: Text('Backup failed. Nothing was saved.')),
        );
        break;
    }
  }

  Future<void> _emptyTrash(BuildContext context, WidgetRef ref) async {
    final trash =
        ref.read(trashItemsProvider).valueOrNull ?? const <VaultItem>[];
    if (trash.isEmpty) return;
    final count = trash.length;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Empty trash?',
      message:
          'Permanently delete $count item${count == 1 ? '' : 's'} in Trash? '
          'This cannot be undone.',
      confirmLabel: 'Empty trash',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await ref.read(appControllerProvider.notifier).emptyTrash();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Permanently deleted $count item${count == 1 ? '' : 's'} from Trash.',
            ),
          ),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Could not empty Trash.')));
      }
    }
  }

  Future<void> _deleteVault(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete this vault?',
      message:
          'This permanently erases every photo, video, note, album, and key '
          'stored in this vault on this device. Other vaults and exported '
          'backup files are not affected. This cannot be undone.',
      confirmLabel: 'Continue',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    final password = await promptForPassword(
      context,
      title: 'Confirm vault password',
      message: 'Enter this vault\'s password to permanently delete it.',
      confirmLabel: 'Delete vault',
    );
    if (password == null || password.isEmpty || !context.mounted) return;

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
                  Expanded(child: Text('Deleting vault data…')),
                ],
              ),
            ),
          ),
    ).then((_) => dialogOpen = false);

    final error = await ref
        .read(appControllerProvider.notifier)
        .deleteCurrentVault(password);
    if (dialogOpen && navigator.mounted) navigator.pop();
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Restore from encrypted backup?',
      message:
          'The backup is added as another vault and the app locks. '
          'Unlock it with the password or recovery key that was valid when '
          'the backup was made.',
      confirmLabel: 'Choose backup',
    );
    if (!confirmed || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final result =
        await ref.read(appControllerProvider.notifier).restoreBackup();
    switch (result.outcome) {
      case RestoreOutcome.restored:
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Backup restored. Unlock it with its original password or recovery key.',
            ),
          ),
        );
        break;
      case RestoreOutcome.cancelled:
        break;
      case RestoreOutcome.failed:
        messenger.showSnackBar(
          SnackBar(
            content: Text(result.error ?? 'Could not restore that backup'),
          ),
        );
        break;
    }
  }

  void _showAbout(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: scheme.surfaceContainerHigh,
            title: const Text('Vault Gallery'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppServices.aboutText,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Version ${AppServices.appVersion}',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          ),
    );
  }
}

class _BackupReminderCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback onBackup;

  const _BackupReminderCard({
    required this.title,
    required this.subtitle,
    required this.onBackup,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF2A2114),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF57431F)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(
              Icons.backup_outlined,
              size: 20,
              color: Color(0xFFE9B872),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFF1DDB5),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: Color(0xFFC9B58F),
                  ),
                ),
                const SizedBox(height: 2),
                TextButton(
                  onPressed: onBackup,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 34),
                    foregroundColor: const Color(0xFFE9B872),
                  ),
                  child: const Text('Back up now'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StorageBreakdown extends StatelessWidget {
  final AsyncValue<StorageStats> statsAsync;

  const _StorageBreakdown({required this.statsAsync});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final stats = statsAsync.valueOrNull;

    Widget row(String label, int? bytes, {bool bold = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                  color: bold ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
            Text(
              bytes == null ? '—' : formatBytes(bytes),
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    Widget child;
    if (stats == null && statsAsync.isLoading) {
      child = const Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 12),
          Text('Calculating storage…', style: TextStyle(fontSize: 13)),
        ],
      );
    } else if (stats == null) {
      child = Text(
        'Storage usage is unavailable.',
        style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
      );
    } else {
      child = Column(
        children: [
          row('Originals', stats.originalsBytes),
          row('Thumbnails', stats.thumbnailsBytes),
          row('Trash', stats.trashBytes),
          row('Temporary video', stats.tempBytes),
          row('Database', stats.databaseBytes),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Divider(color: scheme.outlineVariant, height: 1),
          ),
          row('Total', stats.totalBytes, bold: true),
        ],
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: child,
    );
  }
}

class ChangePasswordScreen extends ConsumerStatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  ConsumerState<ChangePasswordScreen> createState() =>
      _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends ConsumerState<ChangePasswordScreen> {
  final TextEditingController _currentController = TextEditingController();
  final TextEditingController _newController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final current = _currentController.text;
    if (current.isEmpty) {
      setState(() => _error = 'Enter your current password.');
      return;
    }
    final password = _newController.text;
    final policyError = PasswordPolicy.validate(password);
    if (policyError != null) {
      setState(() => _error = policyError);
      return;
    }
    if (password != _confirmController.text) {
      setState(() => _error = 'The passwords do not match.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await ref
        .read(appControllerProvider.notifier)
        .changePassword(current, password);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _busy = false;
        _error = error;
      });
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(const SnackBar(content: Text('Password changed.')));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Change password')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Enter your current password, then choose a new one. Your '
                    'recovery key keeps working, and your files are not '
                    're-encrypted.',
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 22),
                  PasswordField(
                    controller: _currentController,
                    label: 'Current password',
                    autofocus: true,
                    enabled: !_busy,
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 14),
                  PasswordField(
                    controller: _newController,
                    label: 'New password',
                    enabled: !_busy,
                    textInputAction: TextInputAction.next,
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 14),
                  PasswordField(
                    controller: _confirmController,
                    label: 'Confirm new password',
                    enabled: !_busy,
                    onSubmitted: (_) => _submit(),
                  ),
                  const SizedBox(height: 14),
                  StrengthMeter(password: _newController.text),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    ErrorBanner(message: _error!),
                  ],
                  const SizedBox(height: 22),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child:
                        _busy
                            ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                              ),
                            )
                            : const Text('Update password'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows a freshly generated recovery key once. The Done button unlocks only
/// after the checkbox is ticked.
class RecoveryKeyScreen extends StatefulWidget {
  final String encoded;

  const RecoveryKeyScreen({super.key, required this.encoded});

  @override
  State<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  bool _saved = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Recovery key')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(
                    Icons.key_rounded,
                    size: 40,
                    color: Color(0xFF7ED9B6),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'New recovery key',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Your previous recovery key no longer works. This new key '
                    'will not be shown again — save it now, away from your phone.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 22),
                  RecoveryKeyPanel(
                    encoded: widget.encoded,
                    saved: _saved,
                    onSavedChanged: (v) => setState(() => _saved = v),
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed:
                        _saved ? () => Navigator.of(context).maybePop() : null,
                    child: const Text('Done'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
