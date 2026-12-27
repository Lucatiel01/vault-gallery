import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_controller.dart';
import 'navigation.dart';
import 'providers.dart';

/// Locks the vault when the app leaves the foreground (immediately by default,
/// after an optional grace period configured in Settings) unless a system
/// picker/dialog is actively in flight.
class AutoLockGate extends ConsumerStatefulWidget {
  final Widget child;

  const AutoLockGate({super.key, required this.child});

  @override
  ConsumerState<AutoLockGate> createState() => _AutoLockGateState();
}

class _AutoLockGateState extends ConsumerState<AutoLockGate>
    with WidgetsBindingObserver {
  Timer? _timer;
  DateTime? _leftForegroundAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (ref.read(appControllerProvider) is! AppUnlocked) return;
    final controller = ref.read(appControllerProvider.notifier);

    if (lifecycle == AppLifecycleState.hidden ||
        lifecycle == AppLifecycleState.paused) {
      if (controller.isSystemDialogInFlight) return;
      if (_leftForegroundAt != null) return;
      _leftForegroundAt = DateTime.now();
      final grace = controller.lockGraceSeconds;
      if (grace <= 0) {
        _lockNow();
      } else {
        _timer?.cancel();
        _timer = Timer(Duration(seconds: grace), _lockNow);
      }
    } else if (lifecycle == AppLifecycleState.resumed) {
      final leftAt = _leftForegroundAt;
      if (leftAt == null) return;
      _leftForegroundAt = null;
      _timer?.cancel();
      _timer = null;
      final grace = controller.lockGraceSeconds;
      if (DateTime.now().difference(leftAt) >= Duration(seconds: grace)) {
        _lockNow();
      }
    }
  }

  void _lockNow() {
    _timer?.cancel();
    _timer = null;
    _leftForegroundAt = null;
    if (!mounted) return;
    unawaited(ref.read(appControllerProvider.notifier).lock());
  }

  @override
  Widget build(BuildContext context) {
    // Whenever the app is no longer unlocked, drop every pushed route so no
    // decrypted screen (viewer, import progress, settings sub-screen, dialog)
    // can stay on top of the lock screen.
    ref.listen<AppState>(appControllerProvider, (previous, next) {
      if (next is AppUnlocked) return;
      if (previous is AppUnlocked || next is AppLocked) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
        });
      }
    });
    return widget.child;
  }
}
