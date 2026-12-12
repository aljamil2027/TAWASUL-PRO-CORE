import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test(
    'Sprint 2 migration is idempotent for 4,340 entities and 900 phones with integrity check',
    () async {
      final directory = await Directory.systemTemp.createTemp('tawasul_sprint2_scale');
      addTearDown(() => directory.delete(recursive: true));
      final dbPath = path.join(directory.path, 'sprint2_migration.sqlite');
      final database = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, _) async {
            // Build the shipped Sprint 1 schema but intentionally omit the
            // additive Sprint 2 soft-merge migration.
            await db.execute(DatabaseSchema.createSystemProbeSql);
            await DatabaseSchema.createHybridSchema(db);
            await DatabaseSchema.createImportSchema(db);
            await DatabaseSchema.createWorkflowSchema(db);
            await DatabaseSchema.ensureContactIntelligenceSchema(db);
          },
        ),
      );
      try {
        final beforeColumns = (await database.rawQuery('PRAGMA table_info(entities)'))
            .map((row) => row['name'])
            .toSet();
        expect(beforeColumns, isNot(contains('merged_into_entity_id')));
        expect(
          await database.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='contact_merge_history'",
          ),
          isEmpty,
        );

        final now = '2026-12-11T00:00:00.000Z';
        final batch = database.batch();
        for (var index = 0; index < 4340; index++) {
          batch.insert('entities', <String, Object?>{
            'id': 'migration-entity-$index',
            'entity_type': 'person',
            'display_name': 'Synthetic Contact $index',
            'search_normalized': 'synthetic contact $index',
            'trust_level': 'unknown',
            'is_archived': 0,
            'notes': '',
            'created_at_utc': now,
            'updated_at_utc': now,
            'revision': 1,
          });
        }
        for (var index = 0; index < 900; index++) {
          final digits = index.toString().padLeft(7, '0');
          batch.insert('entity_phones', <String, Object?>{
            'id': 'migration-phone-$index',
            'entity_id': 'migration-entity-$index',
            'label': 'mobile',
            'raw_number': '077$digits',
            'normalized_e164': '+96777$digits',
            'phone_type': 'personal',
            'is_primary': 1,
            'is_active': 1,
            'status': 'active',
            'position': 0,
            'created_at_utc': now,
            'updated_at_utc': now,
          });
        }
        await batch.commit(noResult: true);

        await database.transaction<void>((transaction) async {
          await DatabaseSchema.ensureSoftMergeSchema(transaction);
          await DatabaseSchema.ensureSoftMergeSchema(transaction);
        });

        final columnsAfter = (await database.rawQuery('PRAGMA table_info(entities)'))
            .map((row) => row['name'])
            .toSet();
        expect(columnsAfter, contains('merged_into_entity_id'));
        final mergeHistory = await database.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='contact_merge_history'",
        );
        expect(mergeHistory, hasLength(1));
        final entityCount = (await database.rawQuery(
          'SELECT COUNT(*) AS count FROM entities',
        )).single['count'];
        final phoneCount = (await database.rawQuery(
          'SELECT COUNT(*) AS count FROM entity_phones',
        )).single['count'];
        expect(entityCount, 4340);
        expect(phoneCount, 900);
        final integrity = (await database.rawQuery('PRAGMA integrity_check'))
            .single.values.first;
        expect(integrity, 'ok');

        // ignore: avoid_print
        print(
          'SPRINT2_MIGRATION entities=$entityCount phones=$phoneCount idempotent=true integrity_check=$integrity',
        );
      } finally {
        await database.close();
      }
    },
  );
}
