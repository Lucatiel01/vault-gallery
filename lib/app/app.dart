import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../presentation/screens/home_shell.dart';
import '../presentation/screens/setup_screen.dart';
import '../presentation/screens/unlock_screen.dart';
import '../presentation/widgets/common.dart';
import 'app_controller.dart';
import 'auto_lock_gate.dart';
import 'navigation.dart';
import 'providers.dart';

class VaultGalleryApp extends StatelessWidget {
  const VaultGalleryApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vault Gallery',
      navigatorKey: appNavigatorKey,
      debugShowCheckedModeBanner: false,
      theme: buildDarkTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: ThemeMode.dark,
      home: const AutoLockGate(child: _RootRouter()),
    );
  }
}

const Color _bg = Color(0xFF0B0E11);
const Color _surface = Color(0xFF12161A);
const Color _surfaceHigh = Color(0xFF1A2026);
const Color _accent = Color(0xFF7ED9B6);
const Color _danger = Color(0xFFFF7A7A);

ThemeData buildDarkTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF3FB58E),
    brightness: Brightness.dark,
  ).copyWith(
    primary: _accent,
    onPrimary: const Color(0xFF06251C),
    secondary: const Color(0xFFE9B872),
    onSecondary: const Color(0xFF2B1A04),
    surface: _surface,
    onSurface: const Color(0xFFE8EDF1),
    onSurfaceVariant: const Color(0xFF9BA6B0),
    surfaceContainerLowest: _bg,
    surfaceContainerLow: const Color(0xFF0F1317),
    surfaceContainer: _surface,
    surfaceContainerHigh: _surfaceHigh,
    surfaceContainerHighest: const Color(0xFF222A31),
    outline: const Color(0xFF3A444D),
    outlineVariant: const Color(0xFF273038),
    error: _danger,
    onError: const Color(0xFF3A0A0A),
  );

  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide.none,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: _bg,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: const AppBarTheme(
      backgroundColor: _bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 21,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: Color(0xFFE8EDF1),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: const Color(0xFF0F1317),
      surfaceTintColor: Colors.transparent,
      indicatorColor: _accent.withValues(alpha: 0.16),
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? _accent : const Color(0xFF8E9AA4),
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? _accent : const Color(0xFF8E9AA4),
          size: 24,
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: _surfaceHigh,
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _accent, width: 1.4),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _danger, width: 1.2),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _danger, width: 1.4),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      hintStyle: const TextStyle(color: Color(0xFF6F7B85)),
      labelStyle: const TextStyle(color: Color(0xFF9BA6B0)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: const BorderSide(color: Color(0xFF2E3841)),
        foregroundColor: const Color(0xFFD5DEE5),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: _accent,
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF243038),
      contentTextStyle: const TextStyle(color: Color(0xFFE8EDF1)),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: Color(0xFFB7C2CB),
      contentPadding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
    ),
    dividerTheme: const DividerThemeData(
      color: Color(0xFF1E262D),
      thickness: 1,
      space: 1,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: _accent),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: _accent,
      selectionColor: Color(0x557ED9B6),
    ),
  );
}

class _RootRouter extends ConsumerWidget {
  const _RootRouter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appControllerProvider);
    switch (state) {
      case AppBooting():
        return const _SplashScreen();
      case AppNeedsSetup():
        return const SetupScreen();
      case AppLocked():
        return const UnlockScreen();
      case AppUnlocked(:final session):
        return HomeShell(key: ValueKey(session.location.folderId));
    }
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandMark(size: 68),
            const SizedBox(height: 24),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
          ],
        ),
      ),
    );
  }
}

/// Haptic helper used by a few screens; kept here to avoid importing services
/// everywhere.
void lightHaptic() {
  HapticFeedback.selectionClick();
}
