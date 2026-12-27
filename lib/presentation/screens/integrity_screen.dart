import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../domain/vault_integrity.dart';
import '../widgets/common.dart';

/// Re-decrypts and hashes every original (and decrypts every thumbnail) in the
/// background, reporting any files that fail authentication / are missing.
class IntegrityCheckScreen extends ConsumerStatefulWidget {
  const IntegrityCheckScreen({super.key});

  @override
  ConsumerState<IntegrityCheckScreen> createState() =>
      _IntegrityCheckScreenState();
}

class _IntegrityCheckScreenState extends ConsumerState<IntegrityCheckScreen> {
  bool _running = true;
  int _checked = 0;
  int _total = 0;
  IntegrityReport? _report;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _run();
    });
  }

  Future<void> _run() async {
    final session = ref.read(sessionProvider);
    if (session == null) {
      setState(() {
        _running = false;
        _error = 'The vault is locked.';
      });
      return;
    }
    try {
      final report = await verifyVaultIntegrity(
        repository: session.repository,
        blobStore: session.blobStore,
        onProgress: (checked, total) {
          if (!mounted) return;
          setState(() {
            _checked = checked;
            _total = total;
          });
        },
        isCancelled: () => !mounted || session.isClosed,
      );
      if (!mounted || session.isClosed) return;
      setState(() {
        _report = report;
        _running = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = 'Could not complete the verification.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final report = _report;

    Widget body;
    if (_running) {
      final progress = _total > 0 ? _checked / _total : null;
      body = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 34,
              height: 34,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(height: 22),
            const Text(
              'Verifying vault integrity',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              _total > 0
                  ? 'Checked $_checked of $_total items…'
                  : 'Reading encrypted files…',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13.5),
            ),
            const SizedBox(height: 18),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Every original is decrypted and hashed; every thumbnail is '
              'decrypted. Large files are checked in the background.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      );
    } else if (_error != null) {
      body = EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Verification failed',
        message: _error!,
      );
    } else if (report != null) {
      if (report.isClean) {
        body = SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.verified_user_rounded,
                size: 64,
                color: scheme.primary,
              ),
              const SizedBox(height: 16),
              const Text(
                'Vault is intact',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              Text(
                'Verified ${report.verifiedOriginals} original'
                '${report.verifiedOriginals == 1 ? '' : 's'} and '
                '${report.verifiedThumbnails} thumbnail'
                '${report.verifiedThumbnails == 1 ? '' : 's'} '
                '(${report.checkedItems} item${report.checkedItems == 1 ? '' : 's'} checked). '
                'All content decrypted and matched its SHA-256 hash.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('Done'),
              ),
            ],
          ),
        );
      } else {
        body = Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              child: Column(
                children: [
                  Icon(
                    Icons.report_problem_rounded,
                    size: 56,
                    color: scheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '${report.issues.length} damaged item'
                    '${report.issues.length == 1 ? '' : 's'} found',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: scheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${report.verifiedOriginals} of ${report.checkedItems} '
                    'originals verified clean. The items below could not be '
                    'authenticated or are missing. Restore them from a backup '
                    'if you have one.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.45,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                itemCount: report.issues.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final issue = report.issues[index];
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: scheme.error.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.broken_image_outlined,
                          color: scheme.error,
                          size: 22,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                issue.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              for (final reason in issue.reasons)
                                Text(
                                  reason,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.35,
                                    color: scheme.error,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('Done'),
                  ),
                ),
              ),
            ),
          ],
        );
      }
    } else {
      body = const SizedBox.shrink();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Vault integrity')),
      body: Center(child: body),
    );
  }
}
