import 'package:flutter/widgets.dart';

/// Root navigator key. When the vault locks (or a backup restore switches to
/// the unlock screen), [AutoLockGate] pops every pushed route (viewer, import
/// progress, settings sub-screens, dialogs) so decrypted content is removed
/// from the tree along with its resources.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'appNavigator',
);
