import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/providers.dart';
import '../../core/crypto/password_policy.dart';
import '../../domain/models.dart';

// -----------------------------------------------------------------------------
// Formatting helpers
// -----------------------------------------------------------------------------

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(gb < 10 ? 2 : 1)} GB';
}

String formatDuration(int durationMs) {
  final totalSeconds = (durationMs / 1000).round();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

String formatDayHeader(int epochMs) {
  return DateFormat(
    'EEEE, MMM d, y',
  ).format(DateTime.fromMillisecondsSinceEpoch(epochMs));
}

String formatShortDate(int epochMs) {
  return DateFormat(
    'MMM d, y · h:mm a',
  ).format(DateTime.fromMillisecondsSinceEpoch(epochMs));
}

/// Number of columns for media grids: 3 on phones in portrait, growing on
/// wide/landscape screens.
int galleryColumns(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  if (width >= 1000) return 6;
  if (width >= 700) return 5;
  if (width >= 480) return 4;
  return 3;
}

/// Number of columns for the album grid.
int albumColumns(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  if (width >= 1000) return 4;
  if (width >= 600) return 3;
  return 2;
}

void selectionHaptic() {
  HapticFeedback.mediumImpact();
}

/// Groups timestamp into a local calendar-day key for timeline sections.
String dayKey(int epochMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(epochMs);
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

// -----------------------------------------------------------------------------
// Dialogs
// -----------------------------------------------------------------------------

Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  bool destructive = false,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<bool>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          backgroundColor: scheme.surfaceContainerHigh,
          title: Text(title),
          content: Text(
            message,
            style: TextStyle(color: scheme.onSurfaceVariant, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style:
                  destructive
                      ? FilledButton.styleFrom(
                        backgroundColor: scheme.error,
                        foregroundColor: scheme.onError,
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                      )
                      : FilledButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                      ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(confirmLabel),
            ),
          ],
        ),
  );
  return result ?? false;
}

/// Asks for the vault password (e.g. before regenerating the recovery key).
Future<String?> promptForPassword(
  BuildContext context, {
  required String title,
  String? message,
  String confirmLabel = 'Continue',
}) async {
  final controller = TextEditingController();
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<String>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          backgroundColor: scheme.surfaceContainerHigh,
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    message,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13.5,
                      height: 1.4,
                    ),
                  ),
                ),
              TextField(
                controller: controller,
                obscureText: true,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(labelText: 'Vault password'),
                onSubmitted: (_) => Navigator.pop(ctx, controller.text),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
              ),
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: Text(confirmLabel),
            ),
          ],
        ),
  );
  controller.dispose();
  return result;
}

// -----------------------------------------------------------------------------
// Form widgets
// -----------------------------------------------------------------------------

class PasswordField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final bool autofocus;
  final bool enabled;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;

  const PasswordField({
    super.key,
    required this.controller,
    this.label = 'Vault password',
    this.autofocus = false,
    this.enabled = true,
    this.textInputAction = TextInputAction.done,
    this.onSubmitted,
    this.onChanged,
  });

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      obscureText: _obscure,
      enabled: widget.enabled,
      autofocus: widget.autofocus,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: TextInputType.visiblePassword,
      textInputAction: widget.textInputAction,
      onSubmitted: widget.onSubmitted,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        labelText: widget.label,
        prefixIcon: const Icon(Icons.key_rounded, size: 20),
        suffixIcon: IconButton(
          tooltip: _obscure ? 'Show password' : 'Hide password',
          icon: Icon(
            _obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
            size: 20,
          ),
          onPressed: () => setState(() => _obscure = !_obscure),
        ),
      ),
    );
  }
}

class StrengthMeter extends StatelessWidget {
  final String password;

  const StrengthMeter({super.key, required this.password});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = PasswordPolicy.strength(password);
    final label = PasswordPolicy.strengthLabel(score);
    final color =
        score < 0.25
            ? scheme.error
            : score < 0.5
            ? const Color(0xFFE9B872)
            : scheme.primary;
    final hint =
        password.isEmpty
            ? 'Minimum 12 characters. A few random words works well.'
            : '$label passphrase';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: password.isEmpty ? 0 : score.clamp(0.04, 1.0),
            minHeight: 5,
            backgroundColor: scheme.surfaceContainerHighest,
            color: color,
          ),
        ),
        const SizedBox(height: 7),
        Text(
          hint,
          style: TextStyle(
            fontSize: 12,
            fontWeight: password.isEmpty ? FontWeight.w500 : FontWeight.w600,
            color: password.isEmpty ? scheme.onSurfaceVariant : color,
          ),
        ),
      ],
    );
  }
}

class RecoveryKeyPanel extends StatelessWidget {
  final String encoded;
  final bool saved;
  final ValueChanged<bool>? onSavedChanged;
  final bool showCheckbox;

  const RecoveryKeyPanel({
    super.key,
    required this.encoded,
    required this.saved,
    this.onSavedChanged,
    this.showCheckbox = true,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
          decoration: BoxDecoration(
            color: const Color(0xFF111C1A),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFF24443A)),
          ),
          child: Text(
            encoded,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 15,
              height: 1.75,
              letterSpacing: 0.6,
              fontWeight: FontWeight.w600,
              color: Color(0xFFBDEBD9),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Center(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: QrImageView(
              data: encoded,
              version: QrVersions.auto,
              size: 188,
              backgroundColor: Colors.white,
              eyeStyle: const QrEyeStyle(
                eyeShape: QrEyeShape.square,
                color: Color(0xFF0B1A15),
              ),
              dataModuleStyle: const QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.square,
                color: Color(0xFF0B1A15),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Scan with a camera to print or copy it by hand.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Write this key down and store it away from your phone. '
                'It is shown only once. Anyone with this key can open the vault, '
                'and if you lose both your password and this key, the vault cannot be recovered.',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        if (showCheckbox) ...[
          const SizedBox(height: 8),
          CheckboxListTile(
            value: saved,
            onChanged: (v) => onSavedChanged?.call(v ?? false),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: scheme.primary,
            checkColor: scheme.onPrimary,
            title: const Text(
              'I saved my recovery key',
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Content widgets
// -----------------------------------------------------------------------------

/// Decrypts and shows an item's thumbnail from memory. Never touches disk.
class ItemThumbnail extends ConsumerStatefulWidget {
  final VaultItem item;

  const ItemThumbnail({super.key, required this.item});

  @override
  ConsumerState<ItemThumbnail> createState() => _ItemThumbnailState();
}

class _ItemThumbnailState extends ConsumerState<ItemThumbnail> {
  Uint8List? _bytes;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (widget.item.thumbFile != null) {
      final cached = ref.read(thumbnailCacheProvider).get(widget.item.id);
      if (cached != null) {
        _bytes = cached;
      } else {
        _load();
      }
    }
  }

  @override
  void didUpdateWidget(covariant ItemThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.thumbFile != widget.item.thumbFile) {
      _bytes = null;
      _loading = false;
      if (widget.item.thumbFile != null) {
        final cached = ref.read(thumbnailCacheProvider).get(widget.item.id);
        if (cached != null) {
          _bytes = cached;
        } else {
          _load();
        }
      }
    }
  }

  Future<void> _load() async {
    final item = widget.item;
    if (item.thumbFile == null) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final cache = ref.read(thumbnailCacheProvider);
    setState(() => _loading = true);
    try {
      final bytes = await loadThumbnailBytes(
        item: item,
        session: session,
        cache: cache,
      );
      if (!mounted || widget.item.id != item.id) return;
      setState(() {
        _bytes = bytes;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || widget.item.id != item.id) return;
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bytes = _bytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
      );
    }
    final isNote = widget.item.kind == ItemKind.note;
    return Container(
      color: scheme.surfaceContainerHigh,
      alignment: Alignment.center,
      child:
          _loading
              ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : Icon(
                isNote
                    ? Icons.notes_rounded
                    : widget.item.kind == ItemKind.video
                    ? Icons.movie_outlined
                    : Icons.image_outlined,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                size: isNote ? 34 : 28,
              ),
    );
  }
}

/// Square grid tile for a photo/video: thumbnail, favorite badge, video badge.
class MediaGridTile extends StatelessWidget {
  final VaultItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selecting;
  final bool selected;

  /// Unique per-route hero tag (e.g. `timeline-<id>`, `favorites-<id>`,
  /// `album-<albumId>-<id>`). Null disables the hero transition.
  final String? heroTag;

  const MediaGridTile({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.selecting = false,
    this.selected = false,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Semantics(
      label: item.title,
      button: true,
      selected: selected,
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ItemThumbnail(item: item),
              if (item.kind == ItemKind.video)
                Positioned(
                  left: 6,
                  bottom: 6,
                  child: _Badge(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.play_arrow_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                        if (item.durationMs != null) ...[
                          const SizedBox(width: 2),
                          Text(
                            formatDuration(item.durationMs!),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              if (item.isFavorite)
                const Positioned(
                  right: 6,
                  top: 6,
                  child: _Badge(
                    child: Icon(
                      Icons.favorite_rounded,
                      size: 13,
                      color: Color(0xFFF27E8A),
                    ),
                  ),
                ),
              if (selecting) ...[
                if (selected)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: scheme.primary, width: 2.5),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 6,
                  top: 6,
                  child: IgnorePointer(
                    child: Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color:
                            selected ? scheme.primary : const Color(0x66000000),
                        border: Border.all(
                          color: selected ? scheme.primary : Colors.white70,
                          width: 1.6,
                        ),
                      ),
                      child:
                          selected
                              ? Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: scheme.onPrimary,
                              )
                              : null,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    final tag = heroTag;
    return tag == null ? content : Hero(tag: tag, child: content);
  }
}

/// App bar shown while multi-select mode is active.
class SelectionAppBar extends StatelessWidget implements PreferredSizeWidget {
  final int selectedCount;
  final int totalCount;
  final VoidCallback onClose;
  final VoidCallback onToggleSelectAll;

  const SelectionAppBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.onClose,
    required this.onToggleSelectAll,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final allSelected = totalCount > 0 && selectedCount == totalCount;
    return AppBar(
      leading: IconButton(
        tooltip: 'Close selection',
        icon: const Icon(Icons.close_rounded),
        onPressed: onClose,
      ),
      title: Text(
        '$selectedCount selected',
        style: const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w600,
          color: Color(0xFFE8EDF1),
        ),
      ),
      actions: [
        IconButton(
          tooltip: allSelected ? 'Clear selection' : 'Select all',
          icon: Icon(
            allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
          ),
          onPressed: totalCount == 0 ? null : onToggleSelectAll,
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

class SelectionAction {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool destructive;

  const SelectionAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });
}

/// Bottom action bar for multi-select mode.
class SelectionBottomBar extends StatelessWidget {
  final List<SelectionAction> actions;

  const SelectionBottomBar({super.key, required this.actions});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: const Color(0xFF0F1317),
      child: SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Color(0xFF1E262D))),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              for (final action in actions)
                Expanded(
                  child: InkWell(
                    onTap: action.onTap,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 8,
                        horizontal: 4,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            action.icon,
                            size: 24,
                            color:
                                action.onTap == null
                                    ? scheme.onSurfaceVariant.withValues(
                                      alpha: 0.4,
                                    )
                                    : action.destructive
                                    ? scheme.error
                                    : scheme.onSurface,
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              action.label,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color:
                                    action.onTap == null
                                        ? scheme.onSurfaceVariant.withValues(
                                          alpha: 0.5,
                                        )
                                        : action.destructive
                                        ? scheme.error
                                        : scheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Prompts for an album name; returns the trimmed name or null when cancelled.
Future<String?> promptForAlbumName(BuildContext context) async {
  final controller = TextEditingController();
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<String>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          backgroundColor: scheme.surfaceContainerHigh,
          title: const Text('New album'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 60,
            decoration: const InputDecoration(
              labelText: 'Album name',
              counterText: '',
            ),
            onSubmitted:
                (v) => Navigator.pop(ctx, v.trim().isEmpty ? null : v.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
              ),
              onPressed: () {
                final name = controller.text.trim();
                Navigator.pop(ctx, name.isEmpty ? null : name);
              },
              child: const Text('Create'),
            ),
          ],
        ),
  );
  controller.dispose();
  return result;
}

class _Badge extends StatelessWidget {
  final Widget child;

  const _Badge({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0x99000000),
        borderRadius: BorderRadius.circular(6),
      ),
      child: child,
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 32, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.45,
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// App mark: stacked photo cards (no padlock) matching the launcher icon.
class BrandMark extends StatelessWidget {
  final double size;

  const BrandMark({super.key, this.size = 76});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF1B3A31), Color(0xFF0F1F1A)],
                ),
                borderRadius: BorderRadius.circular(size * 0.3),
                border: Border.all(
                  color: const Color(0xFF2A5748),
                  width: size * 0.018,
                ),
              ),
            ),
          ),
          Positioned(
            left: size * 0.35,
            top: size * 0.19,
            child: Transform.rotate(
              angle: -0.12,
              child: Container(
                width: size * 0.35,
                height: size * 0.33,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(size * 0.075),
                  border: Border.all(
                    color: const Color(0xFF62B79B),
                    width: size * 0.03,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: size * 0.21,
            top: size * 0.3,
            child: Transform.rotate(
              angle: 0.05,
              child: Container(
                width: size * 0.4,
                height: size * 0.4,
                decoration: BoxDecoration(
                  color: const Color(0xFFEDF5F1),
                  borderRadius: BorderRadius.circular(size * 0.1),
                ),
                child: const CustomPaint(painter: _BrandPhotoPainter()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrandPhotoPainter extends CustomPainter {
  const _BrandPhotoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(size.width * 0.22),
      ),
    );
    canvas.drawCircle(
      Offset(size.width * 0.71, size.height * 0.26),
      size.width * 0.1,
      Paint()..color = const Color(0xFFE9B872),
    );
    canvas.drawPath(
      Path()
        ..moveTo(size.width * 0.04, size.height * 0.88)
        ..lineTo(size.width * 0.38, size.height * 0.4)
        ..lineTo(size.width * 0.68, size.height * 0.88)
        ..close(),
      Paint()..color = const Color(0xFF1B4A3D),
    );
    canvas.drawPath(
      Path()
        ..moveTo(size.width * 0.46, size.height * 0.88)
        ..lineTo(size.width * 0.7, size.height * 0.48)
        ..lineTo(size.width * 0.97, size.height * 0.88)
        ..close(),
      Paint()..color = const Color(0xFF2C6B58),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class ErrorBanner extends StatelessWidget {
  final String message;

  const ErrorBanner({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: scheme.error,
                fontSize: 13.5,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  final String title;

  const SectionHeader(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 11.5,
          letterSpacing: 1.2,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
