import 'package:sqlite3/sqlite3.dart';

/// Registers Unicode-aware text helpers on a vault database connection.
///
/// SQLite's built-in LOWER/LIKE only case-fold ASCII characters. These
/// functions use Dart's Unicode-aware `toLowerCase()` so title search and
/// name sorting behave the same for non-ASCII titles as the in-memory filters.
void registerVaultSqlFunctions(Database db) {
  db.createFunction(
    functionName: 'vg_lower',
    argumentCount: const AllowedArgumentCount(1),
    deterministic: true,
    function: (args) {
      final value = args[0];
      return value is String ? value.toLowerCase() : value;
    },
  );
  db.createFunction(
    functionName: 'vg_contains',
    argumentCount: const AllowedArgumentCount(2),
    deterministic: true,
    function: (args) {
      final haystack = args[0];
      final needle = args[1];
      if (haystack is! String || needle is! String) return 0;
      return haystack.toLowerCase().contains(needle.toLowerCase()) ? 1 : 0;
    },
  );
}
