import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_controller.dart';
import '../../app/providers.dart';
import '../../domain/biometric_service.dart';
import '../widgets/common.dart';
import 'recovery_screen.dart';

class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key});

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen> {
  final TextEditingController _passwordController = TextEditingController();
  bool _busy = false;
  bool _restoring = false;
  bool _biometricAvailable = false;
  bool _biometricBusy = false;
  String? _error;
  Duration _lockout = Duration.zero;
  Timer? _ticker;

  bool get _interactionBlocked => _busy || _restoring || _biometricBusy;

  @override
  void initState() {
    super.initState();
    _refreshLockout();
    _refreshBiometric();
  }

  Future<void> _refreshBiometric() async {
    final services = ref.read(appServicesProvider);
    var available = false;
    try {
      final status = await services.biometricPlatform.status();
      if (status == BiometricStatus.available) {
        available = await services.vaultManager.hasBiometricEnrollment();
      }
    } catch (_) {
      available = false;
    }
    if (!mounted) return;
    setState(() => _biometricAvailable = available);
  }

  Future<void> _refreshLockout() async {
    final tracker = ref.read(appServicesProvider).attemptTracker;
    final remaining = await tracker.remainingLockout();
    if (!mounted) return;
    setState(() => _lockout = remaining);
    _syncTicker();
  }

  void _syncTicker() {
    _ticker?.cancel();
    _ticker = null;
    if (_lockout <= Duration.zero) return;
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      final tracker = ref.read(appServicesProvider).attemptTracker;
      final remaining = await tracker.remainingLockout();
      if (!mounted) return;
      setState(() => _lockout = remaining);
      if (remaining <= Duration.zero) {
        _ticker?.cancel();
        _ticker = null;
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_interactionBlocked || _lockout > Duration.zero) return;
    FocusScope.of(context).unfocus();
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _error = 'Enter your vault password.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref
        .read(appControllerProvider.notifier)
        .unlock(password);
    if (!mounted) return;
    switch (result) {
      case UnlockResult.success:
        _passwordController.clear();
        // Root router replaces this screen with the unlocked home.
        break;
      case UnlockResult.wrongPassword:
        _passwordController.clear();
        final remaining =
            await ref
                .read(appServicesProvider)
                .attemptTracker
                .remainingLockout();
        if (!mounted) return;
        setState(() {
          _busy = false;
          _error = null;
          _lockout = remaining;
        });
        _syncTicker();
        if (remaining <= Duration.zero) {
          setState(() => _error = 'Wrong password. Try again.');
        }
        break;
      case UnlockResult.lockedOut:
        setState(() => _busy = false);
        await _refreshLockout();
        break;
      case UnlockResult.error:
        setState(() {
          _busy = false;
          _error = 'Could not unlock the vault. Please try again.';
        });
        break;
    }
  }

  Future<void> _biometricSubmit() async {
    if (_interactionBlocked) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _biometricBusy = true;
      _error = null;
    });
    final result =
        await ref.read(appControllerProvider.notifier).unlockWithBiometrics();
    if (!mounted) return;
    switch (result) {
      case BiometricUnlockResult.success:
        _passwordController.clear();
        break;
      case BiometricUnlockResult.cancelled:
        setState(() => _biometricBusy = false);
        break;
      case BiometricUnlockResult.noEnrollment:
        setState(() {
          _biometricBusy = false;
          _biometricAvailable = false;
        });
        break;
      case BiometricUnlockResult.failed:
        setState(() {
          _biometricBusy = false;
          _error = 'Biometric unlock failed. Use your password.';
        });
        await _refreshBiometric();
        break;
    }
  }

  Future<void> _openRecovery() async {
    if (_interactionBlocked) return;
    FocusScope.of(context).unfocus();
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const RecoveryScreen()));
    if (mounted) {
      await _refreshLockout();
      await _refreshBiometric();
    }
  }

  Future<void> _restoreBackup() async {
    if (_interactionBlocked) return;
    FocusScope.of(context).unfocus();
    final confirmed = await showConfirmDialog(
      context,
      title: 'Restore from encrypted backup?',
      message:
          'The backup is added as another vault. Unlock it with the password '
          'or recovery key that was valid when the backup was made.',
      confirmLabel: 'Choose backup',
    );
    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _restoring = true;
      _error = null;
    });
    final result =
        await ref.read(appControllerProvider.notifier).restoreBackup();
    if (!mounted) return;
    setState(() => _restoring = false);
    switch (result.outcome) {
      case RestoreOutcome.restored:
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Backup restored. Unlock it with its original password or recovery key.',
            ),
          ),
        );
        await _refreshLockout();
        await _refreshBiometric();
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lockedOut = _lockout > Duration.zero;
    final seconds = (_lockout.inMilliseconds / 1000).ceil();
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: BrandMark(size: 84)),
                  const SizedBox(height: 28),
                  Text(
                    'Welcome back',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 27,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Enter your vault password to open your photos, videos, and notes.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 28),
                  PasswordField(
                    controller: _passwordController,
                    autofocus: true,
                    enabled: !_interactionBlocked && !lockedOut,
                    onSubmitted: (_) => _submit(),
                  ),
                  if (_biometricAvailable) ...[
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: _interactionBlocked ? null : _biometricSubmit,
                      icon:
                          _biometricBusy
                              ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                ),
                              )
                              : const Icon(Icons.fingerprint_rounded, size: 22),
                      label: Text(
                        _biometricBusy
                            ? 'Waiting for fingerprint…'
                            : 'Unlock with biometrics',
                      ),
                    ),
                  ],
                  if (lockedOut) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2A2114),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF57431F)),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.hourglass_top_rounded,
                            size: 18,
                            color: Color(0xFFE9B872),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Too many attempts. Try again in ${seconds}s.',
                              style: const TextStyle(
                                color: Color(0xFFE9B872),
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else if (_error != null) ...[
                    const SizedBox(height: 14),
                    ErrorBanner(message: _error!),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed:
                        (_interactionBlocked || lockedOut) ? null : _submit,
                    child:
                        _busy
                            ? Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: const [
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                ),
                                SizedBox(width: 12),
                                Text('Opening…'),
                              ],
                            )
                            : const Text('Open vault'),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: _interactionBlocked ? null : _openRecovery,
                    child: const Text('Forgot password? Use recovery key'),
                  ),
                  TextButton(
                    onPressed: _interactionBlocked ? null : _restoreBackup,
                    child:
                        _restoring
                            ? const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                SizedBox(width: 10),
                                Text('Restoring…'),
                              ],
                            )
                            : const Text('Restore from encrypted backup'),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.photo_library_outlined,
                        size: 15,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Encrypted and offline on this device',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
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
