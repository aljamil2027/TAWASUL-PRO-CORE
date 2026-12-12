import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('rollback refuses entities participating in any non-undone merge', () async {
    final database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: DatabaseSchema.create,
        onUpgrade: DatabaseSchema.upgrade,
      ),
    );
    try {
      final repository = ImportRepository(database);
      final inputRows = <ImportContactRow>[
        ImportContactRow(
          rowNumber: 2,
          displayName: 'سجل اختبار survivor',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(rawNumber: '+967770000101', normalizedE164: '+967770000101', isIncomplete: false),
          ],
        ),
        ImportContactRow(
          rowNumber: 3,
          displayName: 'سجل اختبار absorbed',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(rawNumber: '+967770000102', normalizedE164: '+967770000102', isIncomplete: false),
          ],
        ),
      ];
      final analysis = await ImportEngine.analyzeRows(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'synthetic-rollback.csv',
        rows: inputRows,
        existing: await repository.duplicateSnapshot(),
      );
      final jobId = await repository.createPreviewJob(analysis);
      await repository.commit(jobId, analysis);
      final items = await database.query(
        'import_job_items',
        columns: <String>['entity_id'],
        where: 'job_id = ?',
        whereArgs: <Object?>[jobId],
        orderBy: 'created_at_utc ASC, id ASC',
      );
      final survivorId = items[0]['entity_id'] as String;
      final absorbedId = items[1]['entity_id'] as String;
      final now = DateTime.now().toUtc().toIso8601String();
      await database.insert('contact_merge_history', <String, Object?>{
        'merge_id': 'test-active-merge',
        'survivor_entity_id': survivorId,
        'absorbed_entity_id': absorbedId,
        'merged_at_utc': now,
        'survivor_post_merge_revision': 2,
        'absorbed_post_merge_revision': 2,
        'snapshot_json': '{}',
      });

      await expectLater(
        repository.rollback(jobId),
        throwsA(
          isA<StateError>().having(
            (error) => error.toString(),
            'Arabic refusal message',
            contains('لا يمكن التراجع عن الاستيراد'),
          ),
        ),
      );
      expect((await repository.findJob(jobId))!.status, ImportJobStatus.committed);
      expect((await repository.findJob(jobId))!.rollbackState, 'idle');
      expect((await database.query('entities', where: 'id = ?', whereArgs: <Object?>[survivorId])).length, 1);
      expect((await database.query('entities', where: 'id = ?', whereArgs: <Object?>[absorbedId])).length, 1);
    } finally {
      await database.close();
    }
  });
}
