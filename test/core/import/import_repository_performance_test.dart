import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  test('five thousand rows commit and rollback use bounded SQL batches', () async {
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
      final now = DateTime.now().toUtc().toIso8601String();
      await database.insert('entities', <String, Object?>{
        'id': 'host-baseline',
        'entity_type': 'person',
        'display_name': 'سجل أساسي',
        'search_normalized': 'سجل اساسي',
        'trust_level': 'unknown',
        'is_archived': 0,
        'notes': 'يبقى بعد rollback',
        'created_at_utc': now,
        'updated_at_utc': now,
        'revision': 1,
      });
      final repository = ImportRepository(database, defaultCountryCode: '+967');
      final rows = List<ImportContactRow>.generate(
        5000,
        (index) => ImportContactRow(
          rowNumber: index + 2,
          displayName: index.isEven ? 'أَحْمَد $index' : 'مريم $index',
          organization: 'اختبار الأداء',
          notes: 'سجل مولد $index',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '+967777${index.toString().padLeft(6, '0')}',
              normalizedE164: '+967777${index.toString().padLeft(6, '0')}',
              isIncomplete: false,
            ),
          ],
        ),
      );

      final analysisStarted = DateTime.now();
      final analysis = await ImportEngine.analyzeRows(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'host-5000.csv',
        rows: rows,
        existing: await repository.duplicateSnapshot(),
      );
      final analysisMilliseconds = DateTime.now().difference(analysisStarted).inMilliseconds;
      expect(analysis.totalRows, 5000);
      expect(analysis.hasUnresolvedReview, isFalse);

      final job = await repository.createPreviewJob(analysis);
      var lastInsertProgress = 0;
      final insertStarted = DateTime.now();
      await repository.commit(
        job,
        analysis,
        chunkSize: 500,
        onProgress: (progress) => lastInsertProgress = progress.processed,
      );
      final insertMilliseconds = DateTime.now().difference(insertStarted).inMilliseconds;
      expect(lastInsertProgress, 5000);
      expect((await repository.findJob(job))!.status, ImportJobStatus.committed);
      expect(
        (await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'],
        5001,
      );
      expect(
        (await database.rawQuery('SELECT COUNT(*) AS count FROM import_job_items')).single['count'],
        5000,
      );
      expect(
        (await database.rawQuery("SELECT COUNT(*) AS count FROM timeline_events WHERE event_type = 'import_summary'")).single['count'],
        1,
      );

      final timelineBeforeRollback = (await database.rawQuery('SELECT COUNT(*) AS n FROM timeline_events')).single['n'] as int;
      var lastRollbackProgress = 0;
      final rollbackStarted = DateTime.now();
      await repository.rollback(
        job,
        onProgress: (progress) => lastRollbackProgress = progress.processed,
      );
      final rollbackMilliseconds = DateTime.now().difference(rollbackStarted).inMilliseconds;
      expect(lastRollbackProgress, 5000);
      expect((await repository.findJob(job))!.status, ImportJobStatus.rolledBack);
      expect((await repository.findJob(job))!.rollbackState, 'completed');
      expect(
        (await database.rawQuery('SELECT COUNT(*) AS count FROM entities')).single['count'],
        5001,
      );
      expect(
        (await database.rawQuery('SELECT COUNT(*) AS count FROM entities WHERE is_archived = 1 AND merged_into_entity_id IS NULL')).single['count'],
        5000,
      );
      expect(
        (await database.rawQuery('SELECT COUNT(*) AS count FROM entities WHERE is_archived = 0 AND merged_into_entity_id IS NULL')).single['count'],
        1,
      );
      final rollbackFlag = await database.query('app_settings', columns: <String>['value'], where: 'key = ?', whereArgs: const <Object?>['allow_append_only_rollback']);
      expect(rollbackFlag.isEmpty || rollbackFlag.single['value'] == '0', isTrue);
      final timelineAfterRollback = (await database.rawQuery('SELECT COUNT(*) AS n FROM timeline_events')).single['n'] as int;
      expect(timelineAfterRollback, greaterThanOrEqualTo(timelineBeforeRollback));
      expect((await database.rawQuery("SELECT COUNT(*) AS n FROM timeline_events WHERE event_type = 'import_rollback'")).single['n'], 1);
      // ignore: avoid_print
      print('IMPORT_ROLLBACK_SOFT_DELETE entities=5001 archived=5000 active=1 timeline_before=$timelineBeforeRollback timeline_after=$timelineAfterRollback allow_append_only_rollback=${rollbackFlag.isEmpty ? 'absent' : rollbackFlag.single['value']}');
      expect(
        (await database.rawQuery("SELECT COUNT(*) AS count FROM import_job_items WHERE rollback_state = 'processed'")).single['count'],
        5000,
      );
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>['host-baseline'])).single['display_name'],
        'سجل أساسي',
      );

      // The previous Android proof measured 1,023,921 ms for insert alone.
      // Keep the historical number in the machine-readable line so CI logs
      // show the before/after comparison beside the new measurements.
      // ignore: avoid_print
      print(
        'SPRINT3_PERF_HOST historical_insert_ms=1023921 '
        'analysis_ms=$analysisMilliseconds insert_ms=$insertMilliseconds '
        'rollback_ms=$rollbackMilliseconds rows=5000',
      );
      expect(insertMilliseconds, lessThan(120000));
      expect(rollbackMilliseconds, lessThan(120000));
    } finally {
      await database.close();
    }
  });
}
