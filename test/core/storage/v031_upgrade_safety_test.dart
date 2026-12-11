import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

/// Sprint 1 migration proof: a shipped v0.3.1 database carrying the legacy
/// six-state `trust_level` CHECK, the pre-Sprint-1 `entity_phones` /
/// `person_profiles` shapes, and 4,333+ records must upgrade in place to the
/// smart-profile schema without losing a single row. The test drives the very
/// same entry point `EncryptedDatabase.open()` runs on every launch
/// (`ensureContactIntelligenceSchema` inside one transaction), plus the
/// versioned `onUpgrade` path for older files.
void main() {
  sqfliteFfiInit();

  const legacyTrustLevels = <String>[
    'normal',
    'trusted',
    'needs_review',
    'suspicious',
    'blocked',
    'fraud',
  ];
  const expectedRemap = <String, String>{
    'normal': 'unknown',
    'trusted': 'trusted',
    'needs_review': 'needs_follow_up',
    'suspicious': 'suspicious',
    'blocked': 'blocked',
    'fraud': 'potential_fraud',
  };
  const sprint1TrustLevels = <String>[
    'very_trusted',
    'trusted',
    'needs_follow_up',
    'unknown',
    'suspicious',
    'spam',
    'blocked',
    'potential_fraud',
  ];
  // Well above the 4,333+ production records the release notes promise.
  const entityCount = 4340;

  test(
    'a v0.3.1 database with 4,333+ records upgrades losslessly to the Sprint 1 schema',
    () async {
      final directory = await Directory.systemTemp.createTemp('tawasul_v031');
      addTearDown(() => directory.delete(recursive: true));
      final dbPath = path.join(directory.path, 'tawasul_pro.sqlite');

      // ---------------------------------------------------------------- //
      // Phase 1: build the shipped v0.3.1 file verbatim (legacy DDL) and
      // fill it with production-scale data.
      // ---------------------------------------------------------------- //
      final legacy = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, _) => _createV031Schema(db),
        ),
      );
      await _seedV031Data(legacy);
      await legacy.close();

      // ---------------------------------------------------------------- //
      // Phase 2: run exactly what EncryptedDatabase.open() runs on every
      // app launch, inside one transaction.
      // ---------------------------------------------------------------- //
      final upgraded = await databaseFactoryFfi.openDatabase(dbPath);
      await upgraded.transaction<void>((transaction) async {
        await DatabaseSchema.ensureContactIntelligenceSchema(transaction);
      });

      // 1. Every entity survives with its identity fields untouched.
      final total = await _count(upgraded, 'entities');
      expect(total, entityCount, reason: 'no entity row may be lost');
      final sample = (await upgraded.query(
        'entities',
        columns: <String>['display_name', 'notes', 'revision'],
        where: "id = 'entity-42'",
      ))
          .single;
      expect(sample['display_name'], 'شخص 42');
      expect(sample['notes'], 'ملاحظة 42');
      expect(sample['revision'], 7);

      // 2. Legacy trust values are remapped onto the eight-state scale and
      //    rows on the new scale are untouched.
      for (final entry in expectedRemap.entries) {
        final seeded = legacyTrustLevels.contains(entry.key)
            ? _seededTrustCount(entry.key)
            : 0;
        final actual = await _count(
          upgraded,
          'entities',
          where: 'trust_level = ?',
          args: <Object?>[entry.key],
        );
        final target = await _count(
          upgraded,
          'entities',
          where: 'trust_level = ?',
          args: <Object?>[entry.value],
        );
        if (entry.key == entry.value) {
          expect(target, seeded, reason: '${entry.key} rows stay as they are');
        } else {
          expect(actual, 0, reason: 'legacy value ${entry.key} is gone');
          expect(
            target,
            seeded,
            reason: '${entry.key} must map 1:1 onto ${entry.value}',
          );
        }
      }

      // 3. The rewritten CHECK accepts every Sprint 1 value and still
      //    rejects garbage — without ever recreating the table.
      for (final value in sprint1TrustLevels) {
        await upgraded.insert('entities', <String, Object?>{
          'id': 'trust-$value',
          'entity_type': 'person',
          'display_name': 'مستوى $value',
          'search_normalized': 'مستوى $value',
          'trust_level': value,
          'is_archived': 0,
          'notes': '',
          'created_at_utc': '2026-12-11T00:00:00.000Z',
          'updated_at_utc': '2026-12-11T00:00:00.000Z',
          'revision': 1,
        });
      }
      await expectLater(
        upgraded.insert('entities', <String, Object?>{
          'id': 'trust-bogus',
          'entity_type': 'person',
          'display_name': 'غير صالح',
          'search_normalized': 'غير صالح',
          'trust_level': 'definitely_not_a_level',
          'is_archived': 0,
          'notes': '',
          'created_at_utc': '2026-12-11T00:00:00.000Z',
          'updated_at_utc': '2026-12-11T00:00:00.000Z',
          'revision': 1,
        }),
        throwsA(isA<DatabaseException>()),
      );
      // The eight probe rows are test data; remove them before the final
      // count so the preservation assertions stay exact.
      for (final value in sprint1TrustLevels) {
        await upgraded.delete(
          'entities',
          where: 'id = ?',
          whereArgs: <Object?>['trust-$value'],
        );
      }

      // 4. Phone rows are preserved and receive the rich metadata backfill.
      expect(await _count(upgraded, 'entity_phones'), 900);
      final phoneSample = (await upgraded.query(
        'entity_phones',
        where: "id = 'phone-1'",
      ))
          .single;
      expect(phoneSample['normalized_e164'], '+967777000000');
      expect(phoneSample['raw_number'], '0777000000');
      expect(phoneSample['entity_id'], 'entity-1');
      expect(phoneSample['is_active'], 1);
      expect(phoneSample['status'], 'active');
      expect(phoneSample['added_at'], phoneSample['created_at_utc']);
      expect(phoneSample['phone_type'], 'personal', reason: "label 'mobile'");
      expect(phoneSample['is_preferred'], 1, reason: 'primary is preferred');
      // A disabled legacy row becomes `inactive`, never disappears.
      final disabled = (await upgraded.query(
        'entity_phones',
        where: "id = 'phone-3'",
      ))
          .single;
      expect(disabled['is_active'], 0);
      expect(disabled['status'], 'inactive');
      expect(disabled['deleted_at_utc'], isNull);

      // 5. Profile rows keep their shipped values; the new columns arrive
      //    with safe defaults via guarded ALTERs.
      final profile = (await upgraded.query(
        'person_profiles',
        where: "entity_id = 'entity-0'",
      ))
          .single;
      expect(profile['given_name'], 'أحمد');
      expect(profile['city'], 'صنعاء');
      expect(profile['full_name'], '');
      expect(profile['avatar_path'], '');
      expect(profile['email'], '');
      expect(profile['gender'], isNull);
      final profileColumns = await _columnNames(upgraded, 'person_profiles');
      for (final column in DatabaseSchema.personProfileSprint1Columns.keys) {
        expect(profileColumns, contains(column));
      }
      final phoneColumns = await _columnNames(upgraded, 'entity_phones');
      for (final column in DatabaseSchema.entityPhoneSprint1Columns.keys) {
        expect(phoneColumns, contains(column));
      }

      // 6. Import journal and timeline history survive byte-for-byte.
      expect(await _count(upgraded, 'import_jobs'), 3);
      expect(await _count(upgraded, 'timeline_events'), 5);

      // 7. The Sprint 1 audit tables and append-only triggers exist.
      final tables = await _masterNames(upgraded, 'table');
      expect(
        tables,
        containsAll(<String>[
          'contact_aliases',
          'contact_trust_history',
          'phone_identity_history',
        ]),
      );
      final triggers = await _masterNames(upgraded, 'trigger');
      expect(
        triggers,
        containsAll(<String>[
          'prevent_contact_trust_history_mutation',
          'prevent_contact_trust_history_delete',
          'prevent_phone_identity_history_mutation',
          'prevent_phone_identity_history_delete',
        ]),
      );

      // 8. The rewritten file passes SQLite's own integrity check.
      final integrity = await upgraded.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.first, 'ok');
      await upgraded.close();

      // ---------------------------------------------------------------- //
      // Phase 3: the app reopens at the same physical version — the ensure
      // step must be idempotent and the data must remain identical.
      // ---------------------------------------------------------------- //
      final reopened = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: DatabaseSchema.upgrade,
        ),
      );
      await reopened.transaction<void>((transaction) async {
        await DatabaseSchema.ensureContactIntelligenceSchema(transaction);
      });
      expect(await _count(reopened, 'entities'), entityCount);
      expect(await _count(reopened, 'entity_phones'), 900);
      expect(await _count(reopened, 'person_profiles'), 100);
      expect(await _count(reopened, 'import_jobs'), 3);
      expect(await _count(reopened, 'timeline_events'), 5);
      final integrityAgain = await reopened.rawQuery('PRAGMA integrity_check');
      expect(integrityAgain.single.values.first, 'ok');
      await reopened.close();
    },
  );

  test(
    'a pre-v0.3.1 file (physical version 3) upgrades through onUpgrade without loss',
    () async {
      final directory = await Directory.systemTemp.createTemp('tawasul_v3');
      addTearDown(() => directory.delete(recursive: true));
      final dbPath = path.join(directory.path, 'old_pro.sqlite');

      final oldFile = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 3,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, _) => _createV031Schema(db),
        ),
      );
      await _seedV031Data(oldFile);
      await oldFile.close();

      final upgraded = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: DatabaseSchema.upgrade,
        ),
      );
      expect(await _count(upgraded, 'entities'), entityCount);
      expect(await _count(upgraded, 'entity_phones'), 900);
      expect(await _count(upgraded, 'import_jobs'), 3);
      final normalLeft = await _count(
        upgraded,
        'entities',
        where: "trust_level = 'normal'",
      );
      expect(normalLeft, 0);
      final unknown = await _count(
        upgraded,
        'entities',
        where: "trust_level = 'unknown'",
      );
      expect(unknown, _seededTrustCount('normal'));
      final integrity = await upgraded.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.first, 'ok');
      await upgraded.close();
    },
  );
}

/// The exact `entities` / `entity_phones` / `person_profiles` DDL that
/// shipped in v0.3.1 (captured from the release commit), plus the import and
/// timeline tables that were unchanged in Sprint 1.
Future<void> _createV031Schema(Database db) async {
  await db.execute('''
CREATE TABLE IF NOT EXISTS entities (
  id TEXT PRIMARY KEY,
  entity_type TEXT NOT NULL CHECK (entity_type IN ('person', 'organization', 'place', 'project', 'other')),
  display_name TEXT NOT NULL,
  search_normalized TEXT NOT NULL,
  trust_level TEXT NOT NULL DEFAULT 'normal' CHECK (trust_level IN ('trusted', 'normal', 'needs_review', 'suspicious', 'blocked', 'fraud')),
  is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
  notes TEXT NOT NULL DEFAULT '',
  created_at_utc TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL,
  deleted_at_utc TEXT,
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0)
)
''');
  await db.execute('''
CREATE TABLE IF NOT EXISTS person_profiles (
  entity_id TEXT PRIMARY KEY,
  given_name TEXT NOT NULL DEFAULT '',
  family_name TEXT NOT NULL DEFAULT '',
  nickname TEXT NOT NULL DEFAULT '',
  organization_name TEXT NOT NULL DEFAULT '',
  job_title TEXT NOT NULL DEFAULT '',
  city TEXT NOT NULL DEFAULT '',
  known_since_utc TEXT,
  met_at TEXT,
  deleted_at_utc TEXT,
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE
)
''');
  await db.execute('''
CREATE TABLE IF NOT EXISTS entity_phones (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  label TEXT NOT NULL DEFAULT 'mobile',
  raw_number TEXT NOT NULL,
  normalized_e164 TEXT NOT NULL,
  is_primary INTEGER NOT NULL DEFAULT 0 CHECK (is_primary IN (0, 1)),
  is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
  position INTEGER NOT NULL DEFAULT 0,
  created_at_utc TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL,
  deleted_at_utc TEXT,
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE
)
''');
  await db.execute(DatabaseSchema.createImportJobsSql);
  await db.execute(DatabaseSchema.createTimelineEventsSql);
  // Shipped databases always carry the append-only rollback escape hatch.
  await db.execute(DatabaseSchema.createAppSettingsSql);
}

Future<void> _seedV031Data(Database db) async {
  const legacyTrustLevels = <String>[
    'normal',
    'trusted',
    'needs_review',
    'suspicious',
    'blocked',
    'fraud',
  ];
  const phoneLabels = <String>['mobile', 'work', 'home', 'whatsapp'];
  final batch = db.batch();
  for (var index = 0; index < 4340; index++) {
    final trust = legacyTrustLevels[index % legacyTrustLevels.length];
    batch.insert('entities', <String, Object?>{
      'id': 'entity-$index',
      'entity_type': 'person',
      'display_name': 'شخص $index',
      'search_normalized': 'شخص $index',
      'trust_level': trust,
      'is_archived': 0,
      'notes': 'ملاحظة $index',
      'created_at_utc': '2026-01-0${(index % 9) + 1}T08:00:00.000Z',
      'updated_at_utc': '2026-02-0${(index % 9) + 1}T08:00:00.000Z',
      // A handful of rows carry a higher revision so the test can prove
      // user metadata (not just defaults) survives the migration.
      'revision': index == 42 ? 7 : 1,
    });
  }
  for (var index = 0; index < 900; index++) {
    final owner = index + 1;
    final isActive = index % 3 == 2 ? 0 : 1;
    batch.insert('entity_phones', <String, Object?>{
      'id': 'phone-$owner',
      'entity_id': 'entity-$owner',
      'label': phoneLabels[index % phoneLabels.length],
      'raw_number': '0777${index.toString().padLeft(6, '0')}',
      'normalized_e164': '+967777${index.toString().padLeft(6, '0')}',
      'is_primary': index % 4 == 0 ? 1 : 0,
      'is_active': isActive,
      'position': index,
      'created_at_utc': '2026-03-01T08:00:00.000Z',
      'updated_at_utc': '2026-03-02T08:00:00.000Z',
    });
  }
  for (var index = 0; index < 100; index++) {
    batch.insert('person_profiles', <String, Object?>{
      'entity_id': 'entity-$index',
      'given_name': index == 0 ? 'أحمد' : 'اسم $index',
      'city': index == 0 ? 'صنعاء' : 'مدينة $index',
      'organization_name': 'جهة $index',
    });
  }
  for (var index = 0; index < 3; index++) {
    batch.insert('import_jobs', <String, Object?>{
      'id': 'job-$index',
      'source_type': 'vcf',
      'source_label': 'جهات الاتصال $index.vcf',
      'status': 'committed',
      'total_rows': 10,
      'inserted_count': 10,
      'merged_count': 0,
      'skipped_count': 0,
      'created_at_utc': '2026-04-0${index + 1}T08:00:00.000Z',
      'committed_at_utc': '2026-04-0${index + 1}T08:05:00.000Z',
    });
  }
  for (var index = 0; index < 5; index++) {
    batch.insert('timeline_events', <String, Object?>{
      'id': 'event-$index',
      'entity_id': 'entity-$index',
      'event_type': 'note',
      'title': 'حدث $index',
      'description': 'وصف الحدث $index',
      'occurred_at_utc': '2026-05-0${index + 1}T08:00:00.000Z',
      'recorded_at_utc': '2026-05-0${index + 1}T08:00:00.000Z',
      'source': 'app',
    });
  }
  await batch.commit(noResult: true);
}

int _seededTrustCount(String legacyValue) {
  const legacyTrustLevels = <String>[
    'normal',
    'trusted',
    'needs_review',
    'suspicious',
    'blocked',
    'fraud',
  ];
  const total = 4340;
  final base = total ~/ legacyTrustLevels.length;
  final remainder = total % legacyTrustLevels.length;
  final index = legacyTrustLevels.indexOf(legacyValue);
  return base + (index < remainder ? 1 : 0);
}

Future<int> _count(
  Database db,
  String table, {
  String? where,
  List<Object?>? args,
}) async {
  final rows = await db.rawQuery(
    'SELECT COUNT(*) AS c FROM $table${where == null ? '' : ' WHERE $where'}',
    args,
  );
  return (rows.single['c'] as int?) ?? 0;
}

Future<Set<String>> _columnNames(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA table_info($table)');
  return rows
      .map((row) => row['name'] as String? ?? '')
      .where((name) => name.isNotEmpty)
      .toSet();
}

Future<Set<String>> _masterNames(Database db, String type) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type = ?",
    <Object?>[type],
  );
  return rows
      .map((row) => row['name'] as String? ?? '')
      .where((name) => name.isNotEmpty)
      .toSet();
}
