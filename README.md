# Vault Gallery

Vault Gallery is an offline Android app for keeping photos, videos, and notes
in an encrypted local vault. It also works as a normal gallery view of the
media inside that vault.

You can create more than one vault. Every vault has the same header layout, UI,
and features, along with its own password and recovery key. The release build
has no internet permission and no analytics.

Built with Flutter 3.29 / Dart 3.7 and tested on an Honor BRP-NX1 running
Android 16.

## Current state

- `flutter analyze` is clean and `flutter test` passes 151 tests.
- The release APK builds to `build/app/outputs/flutter-apk/app-release.apk`
  (about 55 MB, mostly libmpv native libraries).
- Core flows have been run on the Honor phone: setup, unlock, import/delete,
  notes, albums, backups, recovery, multi-select, trash, and vault deletion.
- The release build still uses the template's debug signing key. Set up a real
  signing key before distributing it.

## Features

**Vaults and unlock**
- Password unlock using Argon2id (64 MiB, 2 iterations, p=1). The KDF runs
  against every vault header in parallel, so unlock time doesn't reveal which
  vault matched.
- Recovery key: 32 random bytes plus a checksum, shown as Crockford base32 text
  and a QR code. Can be regenerated from Settings, which requires the current
  password.
- Optional fingerprint unlock through Android Keystore (Android 11+ with strong
  biometrics). Only one vault can use biometrics at a time; password and
  recovery key always work as fallback.
- Changing the password asks for the current password first.
- Auto-lock when the app goes to the background or the screen turns off, with
  an optional 0/15/30/60 second grace period.
- `FLAG_SECURE` is set, so screenshots and the recents preview stay blank.
- Failed password attempts get escalating delays (0 to 300 seconds).

**Photos, videos, and notes**
- Timeline with SQL-backed paging (60 items per page), title search, optional
  note-text search, type/favorite chips, date range, and sorting by date, name,
  size, or duration. Search and name sorting handle Unicode case folding.
- Full-screen viewer with swipe between items, pinch/double-tap zoom, and
  per-photo rotation.
- Video playback uses `media_kit` / libmpv with Material controls, double-tap
  seek, speed control, and audio/subtitle track selection. It remembers the
  playback position per video and speed per vault. Hardware decoding falls back
  to software automatically for files the device can't decode in hardware.
- Encrypted text notes with pinning, favorites, title/body search, and sorting.
- Albums with covers, rename, move, and remove with undo.
- Multi-select on Timeline, Favorites, Albums, Notes, and Trash for bulk
  favorite, album, trash, restore, and delete actions.

**Importing and trash**
- Imports only from the device gallery, newest first. Each item is encrypted,
  stored atomically, and read back and verified before the original is touched.
- Duplicate detection uses SHA-256 over the plaintext. Duplicates are skipped
  and their originals are left alone.
- An import preference saved per vault controls whether originals are deleted
  after import. When enabled, Android shows one delete confirmation for the
  whole batch. Turning it off keeps every original with no prompt.
- Per-item progress, cancel, retry, and crash-safe resume after unlock.
- Trash keeps items for 30 days. Purging deletes the DB row and key first, then
  checkpoints/vacuums the database and removes the encrypted files.

**Backup, export, and maintenance**
- Encrypted `.vgbackup` export via Android's file picker, verified after saving
  (zip CRCs, header sanity, and database presence).
- Restore from the Setup screen, the lock screen, or Settings. A restored backup
  is added as another vault and opened with the password or recovery key that
  was valid when it was created.
- "Export decrypted copy" in the viewer and note editor saves a single item as a
  plain file through Android's document picker, after a clear warning. The
  temporary plaintext file is deleted right away.
- Vault integrity check re-decrypts and hashes every original and checks every
  thumbnail, listing anything damaged or missing.
- Storage breakdown for originals, thumbnails, trash, temporary video, and the
  database.
- Settings → Danger zone → Delete this vault asks for the vault password, closes
  the database, and removes the whole vault folder. Other vaults and exported
  backups are untouched.

## Security notes

- Each vault has a random 256-bit master key. HKDF-SHA256 derives separate
  `wrap-key` and `db-key` subkeys bound to the vault id.
- `header.bin` is a fixed 256-byte layout with the vault id, KDF parameters, and
  AES-256-GCM wrapped master key slots for the password and recovery key. The
  recovery slot doesn't depend on password KDF parameters, so changing the
  password doesn't break the recovery key.
- Each item has its own random 256-bit file key, wrapped under the vault wrap
  key with the vault id and item id bound as AAD.
- Blobs use a `VGB1` header followed by 64 KiB AES-256-GCM chunks. Chunk AAD
  binds the blob id, total length, chunk index, final-chunk flag, and whether
  it is an original or thumbnail.
- The database is SQLCipher via Drift with a raw HKDF key, `secure_delete`,
  `foreign_keys`, WAL, `synchronous=FULL`, and incremental auto-vacuum.
- Backup archives contain only `header.bin`, `vault.db`, encrypted blobs, and
  thumbnails. `biometric.bin` is stored inside the vault folder and encrypted
  with an Android Keystore key that requires biometric auth for each use.
- Locking clears image caches, wipes key buffers, deletes temporary video
  files, closes the database, and pops every pushed route back to the lock
  screen.

## Project layout

```
lib/
  core/crypto/     header, KDF, HKDF/wrapping, recovery key, blob cipher
  data/            vault folders, blob store, Drift/SQLCipher, platform channels
  domain/          models, vault manager/session, import, trash, notes, backup,
                   export, biometric, gallery queries
  app/             services, controller/state, providers, auto-lock, router
  presentation/    screens and shared widgets
android/.../MainActivity.kt
                   FLAG_SECURE, backup zip, SAF export, biometric prompt
test/              unit, DB, crypto, service, and widget smoke tests
```

## Build and test

Requires Flutter 3.29 / Dart 3.7, JDK 17, Android SDK 36, and NDK
27.0.12077973.

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

If you change Drift tables or columns:

```powershell
dart run build_runner build
```

## Known limitations and rough edges

- Decoy deniability is UI-level, not forensic. Folder timestamps, sizes, and
  blob counts can still differ.
- Dart memory wiping is best effort. Keys are dropped and caches cleared on
  lock, but copies made by the GC or native decoders can't be guaranteed gone.
- Videos are decrypted to a plaintext temp file in the app's private cache
  before playback, so a large video needs roughly its own size in free space.
  The file is deleted on dispose, lock, background, and app start. Streaming
  decryption into libmpv would remove this tradeoff.
- Some codecs (10-bit HEVC, VP9 profile 2, AV1) may only work with software
  decoding and can be slow on 4K files.
- Exported decrypted copies are plaintext files outside the app. Note export
  uses the last saved version of the note.
- Biometric unlock requires Android 11+ and one vault at a time. The
  `biometric.bin` file also reveals that the vault has biometrics enabled.
- Safe backup/copy operations suppress auto-lock while the system picker is
  open.
- Rotation is a display preference and doesn't re-encode the file or change
  thumbnails.
- MediaStore thumbnails of deleted originals may linger in the system gallery.
- Release builds are debug-signed until a real signing key is configured.
