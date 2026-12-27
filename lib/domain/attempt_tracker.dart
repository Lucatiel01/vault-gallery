import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Persistent failed-unlock counter + lockout deadline.
///
/// This must be readable before unlock, so it lives in plaintext in the app's
/// private support directory (NOT in the encrypted vault DB). It is a UI speed
/// bump only: anyone with an offline copy of a header can guess passwords
/// without ever touching it.
///
/// File I/O is synchronous because the file is tiny (a few bytes) and the
/// operations are awaited from UI callbacks where blocking is negligible.
class AttemptTracker {
  static const List<int> delaySecondsByFailure = [0, 0, 5, 15, 30, 60, 300];

  final File file;
  final DateTime Function() clock;

  AttemptTracker({required this.file, DateTime Function()? clock})
    : clock = clock ?? DateTime.now;

  Future<AttemptState> readState() async => _readSync();

  Future<Duration> remainingLockout() async => _remainingSync();

  Future<AttemptState> recordFailure() async {
    final state = _readSync();
    final failures = state.failures + 1;
    final index = (failures - 1).clamp(0, delaySecondsByFailure.length - 1);
    final delaySeconds = delaySecondsByFailure[index];
    final nowMs = clock().millisecondsSinceEpoch;
    final next = AttemptState(
      failures: failures,
      lockedUntilMs: delaySeconds > 0 ? nowMs + delaySeconds * 1000 : null,
    );
    _writeSync(next);
    return next;
  }

  Future<void> recordSuccess() async {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Best effort.
    }
  }

  AttemptState _readSync() {
    if (!file.existsSync()) return const AttemptState(failures: 0);
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) {
        return const AttemptState(failures: 0);
      }
      final failures = decoded['failures'];
      final lockedUntil = decoded['lockedUntilMs'];
      return AttemptState(
        failures: failures is int && failures >= 0 ? failures : 0,
        lockedUntilMs: lockedUntil is int ? lockedUntil : null,
      );
    } catch (_) {
      // Corrupt or unreadable file: treat as no failures rather than bricking
      // the unlock screen.
      return const AttemptState(failures: 0);
    }
  }

  Duration _remainingSync() {
    final lockedUntil = _readSync().lockedUntilMs;
    if (lockedUntil == null) return Duration.zero;
    final remainingMs = lockedUntil - clock().millisecondsSinceEpoch;
    return remainingMs > 0
        ? Duration(milliseconds: remainingMs)
        : Duration.zero;
  }

  void _writeSync(AttemptState state) {
    file.parent.createSync(recursive: true);
    final tmp = File(p.join(file.parent.path, '${p.basename(file.path)}.tmp'));
    tmp.writeAsStringSync(
      jsonEncode({
        'failures': state.failures,
        if (state.lockedUntilMs != null) 'lockedUntilMs': state.lockedUntilMs,
      }),
      flush: true,
    );
    if (file.existsSync()) file.deleteSync();
    tmp.renameSync(file.path);
  }
}

class AttemptState {
  final int failures;
  final int? lockedUntilMs;

  const AttemptState({required this.failures, this.lockedUntilMs});
}
