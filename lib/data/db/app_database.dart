import 'package:drift/drift.dart';

part 'app_database.g.dart';

@DataClassName('ItemRow')
class Items extends Table {
  @override
  String get tableName => 'items';

  TextColumn get id => text()();
  TextColumn get kind => text()();
  TextColumn get title => text()();
  TextColumn get mimeType => text().nullable()();
  IntColumn get sizeBytes => integer()();
  BlobColumn get sha256 => blob()();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  IntColumn get durationMs => integer().nullable()();
  IntColumn get takenAt => integer().nullable()();
  IntColumn get importedAt => integer()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  IntColumn get trashedAt => integer().nullable()();
  BlobColumn get fileKeyWrapped => blob()();
  TextColumn get blobFile => text()();
  TextColumn get thumbFile => text().nullable()();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  IntColumn get updatedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AlbumRow')
class Albums extends Table {
  @override
  String get tableName => 'albums';

  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get coverItemId => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AlbumItemRow')
class AlbumItems extends Table {
  @override
  String get tableName => 'album_items';

  TextColumn get albumId =>
      text().references(Albums, #id, onDelete: KeyAction.cascade)();
  TextColumn get itemId =>
      text().references(Items, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer().withDefault(const Constant(0))();
  IntColumn get addedAt => integer()();

  @override
  Set<Column> get primaryKey => {albumId, itemId};
}

@DataClassName('ImportJobRow')
class ImportJobs extends Table {
  @override
  String get tableName => 'import_jobs';

  TextColumn get id => text()();
  TextColumn get sourceMediaId => text()();
  TextColumn get itemId => text().nullable().references(Items, #id)();
  TextColumn get state => text()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  IntColumn get sourceSize => integer().nullable()();
  IntColumn get sourceModifiedAt => integer().nullable()();
  TextColumn get lastError => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SettingRow')
class Settings extends Table {
  @override
  String get tableName => 'settings';

  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [Items, Albums, AlbumItems, ImportJobs, Settings])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(items, items.pinned);
        await m.addColumn(items, items.updatedAt);
      }
    },
  );
}
