import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../widgets/common.dart';

/// Two steps: enter the recovery key, then set a new vault password.
/// Unlocking succeeds at the end of step 2 and returns to the unlocked app.
class RecoveryScreen extends ConsumerStatefulWidget {
  const RecoveryScreen({super.key});

  @override
  ConsumerState<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends ConsumerState<RecoveryScreen> {
  final TextEditingController _keyController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  int _step = 0;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _keyController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _checkKey() async {
    FocusScope.of(context).unfocus();
    if (_keyController.text.trim().isEmpty) {
      setState(() => _error = 'Enter your recovery key.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await ref
        .read(appControllerProvider.notifier)
        .beginRecovery(_keyController.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      if (error == null) _step = 1;
    });
  }

  Future<void> _finish() async {
    FocusScope.of(context).unfocus();
    final password = _passwordController.text;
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
        .completeRecovery(password);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _busy = false;
        _error = error;
      });
      return;
    }
    // Vault is open now; remove this route so the root router's home shows.
    Navigator.of(context).pop();
  }

  void _back() {
    if (_busy) return;
    if (_step == 1) {
      ref.read(appControllerProvider.notifier).cancelRecovery();
      setState(() {
        _step = 0;
        _error = null;
        _passwordController.clear();
        _confirmController.clear();
      });
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _back),
          title: const Text('Recover vault'),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child:
                    _step == 0
                        ? _buildKeyStep(scheme)
                        : _buildPasswordStep(scheme),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyStep(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.key_rounded, size: 40, color: Color(0xFF7ED9B6)),
        const SizedBox(height: 16),
        Text(
          'Enter your recovery key',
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
          'Type the key exactly as you wrote it down. Dashes and capitals '
          'are optional — the checksum catches typos.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _keyController,
          enabled: !_busy,
          autocorrect: false,
          enableSuggestions: false,
          minLines: 2,
          maxLines: 3,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 15,
            letterSpacing: 0.6,
          ),
          decoration: const InputDecoration(
            hintText: 'XXXXX-XXXXX-XXXXX-XXXXX-…',
            prefixIcon: Icon(Icons.vpn_key_outlined, size: 20),
          ),
          onSubmitted: (_) => _checkKey(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          ErrorBanner(message: _error!),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : _checkKey,
          child:
              _busy
                  ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                  : const Text('Continue'),
        ),
      ],
    );
  }

  Widget _buildPasswordStep(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Center(child: BrandMark(size: 60)),
        const SizedBox(height: 16),
        Text(
          'Set a new password',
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
          'Recovery key accepted. Choose a new password for this vault. '
          'Your recovery key stays the same.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),
        PasswordField(
          controller: _passwordController,
          label: 'New password',
          autofocus: true,
          enabled: !_busy,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 14),
        PasswordField(
          controller: _confirmController,
          label: 'Confirm new password',
          enabled: !_busy,
          onSubmitted: (_) => _finish(),
        ),
        const SizedBox(height: 14),
        StrengthMeter(password: _passwordController.text),
        if (_error != null) ...[
          const SizedBox(height: 14),
          ErrorBanner(message: _error!),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : _finish,
          child:
              _busy
                  ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                  : const Text('Set password & open vault'),
        ),
      ],
    );
  }
}
