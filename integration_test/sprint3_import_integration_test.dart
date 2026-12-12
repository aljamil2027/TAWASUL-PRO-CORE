import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;
import 'package:tawasul_pro/core/identity/uuid_value.dart';
import 'package:tawasul_pro/core/security/key_material.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '✅ Sprint 3 v2-to-v3 import, VCF/CSV, duplicate review, 600-row rollback proof',
    (tester) async {
      await tester.pump();
      final testKey = KeyMaterial.generateEncoded();
      final databasePath = path.join(
        await sqlcipher.getDatabasesPath(),
        'tawasul_sprint3_import.sqlite',
      );
      final databaseFile = File(databasePath);
      await databaseFile.delete().catchError((_) => databaseFile);

      sqlcipher.Database? database;
      try {
        // Build a real logical v2 SQLCipher database, including data that must
        // survive the v2 -> v3 import-table migration.
        final legacy = await sqlcipher.openDatabase(
          databasePath,
          password: testKey,
          version: DatabaseSchema.hybridSchemaVersion,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, version) async {
            await db.execute(DatabaseSchema.createSystemProbeSql);
            await DatabaseSchema.createHybridSchema(db);
          },
        );
        final now = DateTime.utc(2025, 1, 2).toIso8601String();
        await legacy.insert('entities', <String, Object?>{
          'id': 'baseline-entity',
          'entity_type': 'person',
          'display_name': 'أحمد قبل الاستيراد',
          'search_normalized': 'احمد قبل الاستيراد',
          'trust_level': 'unknown',
          'is_archived': 0,
          'notes': 'بيانات v2 لا يجوز فقدانها',
          'created_at_utc': now,
          'updated_at_utc': now,
          'revision': 1,
        });
        await legacy.insert('person_profiles', <String, Object?>{
          'entity_id': 'baseline-entity',
          'given_name': 'أحمد',
          'family_name': 'قبل الاستيراد',
          'organization_name': 'مؤسسة v2',
        });
        await legacy.insert('entity_phones', <String, Object?>{
          'id': 'baseline-phone',
          'entity_id': 'baseline-entity',
          'label': 'mobile',
          'raw_number': '0777123456',
          'normalized_e164': '+967777123456',
          'is_primary': 1,
          'is_active': 1,
          'position': 0,
          'created_at_utc': now,
          'updated_at_utc': now,
        });
        final clientsTagId = UuidValue.stable('system-tag-clients');
        await legacy.insert('entity_tags', <String, Object?>{
          'entity_id': 'baseline-entity',
          'tag_id': clientsTagId,
        });
        await legacy.insert('timeline_events', <String, Object?>{
          'id': 'baseline-event',
          'entity_id': 'baseline-entity',
          'event_type': 'baseline',
          'title': 'حدث سابق',
          'description': 'يجب أن يبقى بعد الترحيل والتراجع',
          'occurred_at_utc': now,
          'recorded_at_utc': now,
          'source': 'v2-proof',
          'is_verified': 1,
        });
        final beforeEntityCount = (await legacy.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'] as int;
        final beforePhoneCount = (await legacy.rawQuery('SELECT COUNT(*) AS count FROM entity_phones')).single['count'] as int;
        final beforeTagCount = (await legacy.rawQuery('SELECT COUNT(*) AS count FROM entity_tags')).single['count'] as int;
        final beforeEventCount = (await legacy.rawQuery('SELECT COUNT(*) AS count FROM timeline_events')).single['count'] as int;
        await legacy.close();

        database = await sqlcipher.openDatabase(
          databasePath,
          password: testKey,
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: DatabaseSchema.upgrade,
        );
        final importTables = await database.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('import_jobs', 'import_job_items', 'duplicate_candidates')",
        );
        expect(importTables, hasLength(3));
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'], beforeEntityCount);
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM entity_phones')).single['count'], beforePhoneCount);
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM entity_tags')).single['count'], beforeTagCount);
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM timeline_events')).single['count'], beforeEventCount);
        expect((await database.query('tags', where: 'id = ?', whereArgs: <Object?>[clientsTagId])).single['name'], 'العملاء');

        final repository = ImportRepository(database, defaultCountryCode: '+967');
        final vcfRows = ImportParsers.parseVcf(
          'BEGIN:VCARD\nVERSION:3.0\nFN:ليلى مراد\nTEL;TYPE=CELL:0096777111222\nEND:VCARD',
        );
        final csvRows = ImportParsers.parseCsv(
          '\uFEFFالاسم,الهاتف\nمريم,0777333444\n',
        );
        expect(vcfRows.single.phones.single.normalizedE164, '+96777111222');
        expect(csvRows.single.phones.single.normalizedE164, '+967777333444');
        final existing = await repository.duplicateSnapshot();

        final vcfAnalysis = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.vcf,
          sourceLabel: 'proof.vcf',
          rows: vcfRows,
          existing: existing,
        );
        final csvAnalysis = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: 'proof.csv',
          rows: csvRows,
          existing: existing,
        );
        final duplicateAnalysis = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: 'duplicate.csv',
          rows: const <ImportContactRow>[
            ImportContactRow(
              rowNumber: 2,
              displayName: 'اسم آخر',
              phones: <ImportPhoneValue>[
                ImportPhoneValue(
                  rawNumber: '0777 123 456',
                  normalizedE164: '+967777123456',
                  isIncomplete: false,
                ),
              ],
            ),
          ],
          existing: existing,
        );
        expect(duplicateAnalysis.candidates.single.classification, ImportClassification.exactPhone);
        expect(duplicateAnalysis.candidates.single.decision, ImportDecision.review);

        final intraFileAnalysis = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.vcf,
          sourceLabel: 'same-file.vcf',
          rows: const <ImportContactRow>[
            ImportContactRow(
              rowNumber: 1,
              displayName: 'هاتف أول',
              phones: <ImportPhoneValue>[
                ImportPhoneValue(
                  rawNumber: '0777 123 456',
                  normalizedE164: '+967777123456',
                  isIncomplete: false,
                ),
              ],
            ),
            ImportContactRow(
              rowNumber: 2,
              displayName: 'هاتف مكرر',
              phones: <ImportPhoneValue>[
                ImportPhoneValue(
                  rawNumber: '+967777123456',
                  normalizedE164: '+967777123456',
                  isIncomplete: false,
                ),
              ],
            ),
          ],
          existing: const <ExistingEntityForDuplicate>[],
        );
        final intraJob = await repository.createPreviewJob(intraFileAnalysis);
        final intraRows = await database.query('duplicate_candidates', where: 'job_id = ?', whereArgs: <Object?>[intraJob]);
        expect(intraRows, hasLength(1));
        expect(intraRows.single['match_scope'], 'intra_file');
        expect(intraRows.single['entity_b_id'], isNull);
        expect(intraRows.single['matched_candidate_id'], isNotNull);

        for (final analysis in <ImportAnalysis>[vcfAnalysis, csvAnalysis]) {
          final job = await repository.createPreviewJob(analysis);
          await repository.commit(job, analysis);
        }

        final afterSmallImports = (await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'] as int;
        final baselinePhonesAfterSmallImports = (await database.rawQuery('SELECT COUNT(*) AS count FROM entity_phones')).single['count'] as int;

        // Keep the Android proof representative but bounded on a software
        // emulator: 600 rows exercises both the 500-row and 100-row commit
        // and rollback chunks. The full 5,000-row stress path lives in host
        // tests where it does not compete with emulator boot/install time.
        final rows = List<ImportContactRow>.generate(
          600,
          (index) => ImportContactRow(
            rowNumber: index + 2,
            displayName: index.isEven ? 'أَحْمَد $index' : 'مريم $index',
            organization: 'اختبار الأداء',
            notes: 'سجل مولد $index',
            phones: <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: index % 3 == 0
                    ? '+967777${index.toString().padLeft(6, '0')}'
                    : index % 3 == 1
                        ? '00967777${index.toString().padLeft(6, '0')}'
                        : '0777${index.toString().padLeft(6, '0')}',
                normalizedE164: '+967777${index.toString().padLeft(6, '0')}',
                isIncomplete: false,
              ),
            ],
          ),
        );
        final analysisStarted = DateTime.now();
        final analysis = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: '600-generated.csv',
          rows: rows,
          existing: await repository.duplicateSnapshot(),
        );
        final analysisMilliseconds = DateTime.now().difference(analysisStarted).inMilliseconds;
        expect(analysis.totalRows, 600);
        expect(analysis.hasUnresolvedReview, isFalse);
        final job = await repository.createPreviewJob(analysis);
        var lastProgress = 0;
        final insertStarted = DateTime.now();
        await repository.commit(
          job,
          analysis,
          chunkSize: 500,
          onProgress: (progress) => lastProgress = progress.processed,
        );
        final insertMilliseconds = DateTime.now().difference(insertStarted).inMilliseconds;
        // ignore: avoid_print
        expect(lastProgress, 600);
        expect((await repository.findJob(job))!.status, ImportJobStatus.committed);
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'], afterSmallImports + 600);
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM entity_phones')).single['count'], baselinePhonesAfterSmallImports + 600);

        var rollbackProgress = 0;
        final rollbackStarted = DateTime.now();
        await repository.rollback(
          job,
          onProgress: (progress) => rollbackProgress = progress.processed,
        );
        final rollbackMilliseconds = DateTime.now().difference(rollbackStarted).inMilliseconds;
        // ignore: avoid_print
        print('SPRINT3_PERF analysis_ms=$analysisMilliseconds insert_ms=$insertMilliseconds rollback_ms=$rollbackMilliseconds rows=${analysis.totalRows}');
        expect(rollbackProgress, 600);
        expect((await repository.findJob(job))!.status, ImportJobStatus.rolledBack);
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'],
          afterSmallImports + 600,
        );
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entities WHERE is_archived = 0')).single['count'],
          afterSmallImports,
        );
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entities WHERE is_archived = 1')).single['count'],
          600,
        );
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entity_phones')).single['count'],
          baselinePhonesAfterSmallImports + 600,
        );
        expect(
          (await database.rawQuery('''
SELECT COUNT(*) AS count
FROM entity_phones p
INNER JOIN entities e ON e.id = p.entity_id
WHERE e.is_archived = 0
''')).single['count'],
          baselinePhonesAfterSmallImports,
        );
        expect((await database.query('entities', where: 'id = ?', whereArgs: <Object?>['baseline-entity'])).single['display_name'], 'أحمد قبل الاستيراد');
        expect((await database.query('entity_phones', where: 'id = ?', whereArgs: <Object?>['baseline-phone'])).single['normalized_e164'], '+967777123456');
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM entity_tags')).single['count'], beforeTagCount);
        expect((await database.rawQuery('SELECT COUNT(*) AS count FROM timeline_events')).single['count'], greaterThanOrEqualTo(beforeEventCount));
        expect(
          await database.query('timeline_events', where: 'event_type = ?', whereArgs: <Object?>['import_rollback']),
          isNotEmpty,
        );

        await database.close();
        database = await sqlcipher.openDatabase(
          databasePath,
          password: testKey,
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: DatabaseSchema.upgrade,
        );
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'],
          afterSmallImports + 600,
        );
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entities WHERE is_archived = 0')).single['count'],
          afterSmallImports,
        );
        expect(
          (await database.rawQuery('SELECT COUNT(*) AS count FROM entities WHERE is_archived = 1')).single['count'],
          600,
        );
        expect((await database.query('import_jobs', where: 'id = ?', whereArgs: <Object?>[job])).single['status'], 'rolled_back');
        // A real SQLCipher header check protects the proof from accidentally
        // using an unencrypted sqflite database.
        final bytes = await databaseFile.openRead(0, 16).fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
        expect(utf8.decode(bytes, allowMalformed: true), isNot(startsWith('SQLite format 3')));
        // The Android integration harness can keep its device bridge alive
        // after the last assertion. This explicit marker lets the bounded CI
        // wrapper distinguish a completed proof from a real timeout.
        // ignore: avoid_print
        print('✅ Sprint 3 smart import, intra-file duplicate, and rollback proof');
      } finally {
        await database?.close();
        await databaseFile.delete().catchError((_) => databaseFile);
      }
    },
  );
}
