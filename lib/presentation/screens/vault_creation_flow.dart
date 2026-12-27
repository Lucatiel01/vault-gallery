import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_controller.dart';
import '../../app/providers.dart';
import '../../core/crypto/password_policy.dart';
import '../../domain/vault_manager.dart';
import '../widgets/common.dart';

/// Two-step vault creation: password + confirm, then recovery key shown once
/// with an "I saved it" checkbox. Used for first-run setup and for adding a
/// decoy vault from Settings (same flow, full symmetry).
class VaultCreationFlow extends ConsumerStatefulWidget {
  final String title;
  final String subtitle;
  final bool isSetup;
  final Future<String?> Function(VaultCreation creation, String password)?
  onContinue;
  final VoidCallback? onBack;

  const VaultCreationFlow({
    super.key,
    required this.title,
    required this.subtitle,
    this.isSetup = false,
    required this.onContinue,
    this.onBack,
  });

  @override
  ConsumerState<VaultCreationFlow> createState() => _VaultCreationFlowState();
}

class _VaultCreationFlowState extends ConsumerState<VaultCreationFlow> {
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  int _step = 0;
  bool _busy = false;
  bool _saved = false;
  String? _error;
  VaultCreation? _creation;
  String _password = '';

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    _password = '';
    super.dispose();
  }

  Future<void> _create() async {
    FocusScope.of(context).unfocus();
    final password = _passwordController.text;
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
    try {
      final creation = await ref
          .read(appControllerProvider.notifier)
          .createVault(password);
      if (!mounted) return;
      setState(() {
        _creation = creation;
        _password = password;
        _step = 1;
        _busy = false;
        _saved = false;
        _error = null;
        _passwordController.clear();
        _confirmController.clear();
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not create the vault. Please try again.';
      });
    }
  }

  Future<void> _continue() async {
    final creation = _creation;
    if (creation == null || !_saved || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onContinue?.call(creation, _password);
    } catch (_) {
      error = 'Something went wrong.';
    }
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _busy = false;
        _error = error;
      });
    } else {
      setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final result =
        await ref.read(appControllerProvider.notifier).restoreBackup();
    if (!mounted) return;
    switch (result.outcome) {
      case RestoreOutcome.restored:
        // Root router switches to the lock screen.
        break;
      case RestoreOutcome.cancelled:
        setState(() => _busy = false);
        break;
      case RestoreOutcome.failed:
        setState(() {
          _busy = false;
          _error = result.error ?? 'Could not restore that backup.';
        });
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar:
          widget.onBack != null
              ? AppBar(
                leading: BackButton(onPressed: _busy ? null : widget.onBack),
                title: const Text('New vault'),
              )
              : null,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child:
                  _step == 0
                      ? _buildPasswordStep(context, scheme)
                      : _buildRecoveryStep(context, scheme),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPasswordStep(BuildContext context, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.isSetup) ...[
          const Center(child: BrandMark(size: 76)),
          const SizedBox(height: 24),
        ],
        Text(
          widget.title,
          textAlign: widget.isSetup ? TextAlign.center : TextAlign.start,
          style: TextStyle(
            fontSize: widget.isSetup ? 28 : 23,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          widget.subtitle,
          textAlign: widget.isSetup ? TextAlign.center : TextAlign.start,
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 28),
        PasswordField(
          controller: _passwordController,
          label: 'Vault password',
          autofocus: widget.isSetup,
          enabled: !_busy,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 14),
        PasswordField(
          controller: _confirmController,
          label: 'Confirm password',
          enabled: !_busy,
          onSubmitted: (_) => _create(),
        ),
        const SizedBox(height: 14),
        StrengthMeter(password: _passwordController.text),
        if (_error != null) ...[
          const SizedBox(height: 14),
          ErrorBanner(message: _error!),
        ],
        const SizedBox(height: 22),
        FilledButton(
          onPressed: _busy ? null : _create,
          child:
              _busy
                  ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                  : const Text('Create vault'),
        ),
        const SizedBox(height: 12),
        Text(
          'Your password is never stored anywhere. If you forget it, '
          'only your recovery key can unlock the vault.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.4,
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (widget.isSetup) ...[
          const SizedBox(height: 22),
          Row(
            children: [
              const Expanded(child: Divider()),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'or',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12.5,
                  ),
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
          const SizedBox(height: 22),
          OutlinedButton.icon(
            onPressed: _busy ? null : _restore,
            icon: const Icon(Icons.settings_backup_restore_rounded, size: 20),
            label: const Text('Restore from encrypted backup'),
          ),
        ],
      ],
    );
  }

  Widget _buildRecoveryStep(BuildContext context, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.key_rounded, size: 40, color: Color(0xFF7ED9B6)),
        const SizedBox(height: 16),
        Text(
          'Save your recovery key',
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
          'If you forget your password, this key is the only way back into '
          'this vault. It is shown once and is not stored on the device.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 22),
        RecoveryKeyPanel(
          encoded: _creation!.recoveryKey.encoded,
          saved: _saved,
          onSavedChanged: (v) => setState(() => _saved = v),
        ),
        const SizedBox(height: 6),
        Text(
          'You can generate a new key later in Settings if this one is lost or exposed.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          ErrorBanner(message: _error!),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: (_saved && !_busy) ? _continue : null,
          child:
              _busy
                  ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                  : Text(widget.isSetup ? 'Enter vault' : 'Done'),
        ),
      ],
    );
  }
}
