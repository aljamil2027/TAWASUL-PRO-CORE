import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

List<ImportContactRow> _rows([int count = 5000]) => List<ImportContactRow>.generate(
  count,
  (index) => ImportContactRow(
    rowNumber: index + 1,
    displayName: 'اسم اصطناعي $index',
    phones: <ImportPhoneValue>[
      ImportParsers.phoneValue('+96777${index.toString().padLeft(7, '0')}'),
    ],
  ),
);

Future<Database> _openDatabase() async {
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseSchema.version,
      onCreate: DatabaseSchema.create,
      onUpgrade: DatabaseSchema.upgrade,
    ),
  );
  await db.insert('entities', <String, Object?>{
    'id': 'sentinel',
    'entity_type': 'person',
    'display_name': 'سجل اصطناعي',
    'search_normalized': 'سجل اصطناعي',
    'trust_level': 'unknown',
    'is_archived': 0,
    'notes': 'بيانات اختبار فقط',
    'created_at_utc': '2026-12-12T00:00:00Z',
    'updated_at_utc': '2026-12-12T00:00:00Z',
    'revision': 1,
  });
  return db;
}

Future<List<Object?>> _databaseState(Database db) async => <Object?>[
  await db.rawQuery('SELECT total_changes() AS changes'),
  await db.query('entities'),
  await db.query('entity_phones'),
  await db.query('import_jobs'),
  await db.query('import_job_items'),
  await db.query('duplicate_candidates'),
  await db.query('number_triage_items'),
  await db.query('timeline_events'),
];

void _pass(String name) {
  // Static test labels only; this line is emitted after the assertions.
  // ignore: avoid_print
  print('IMPORT_TEST_PASS test/core/import/import_worker_test.dart: $name');
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('worker progress emits throttled parse normalize and deduplicate updates', () async {
    final csv = StringBuffer('Name,Phone\n');
    for (var index = 0; index < 1200; index++) {
      csv.writeln('اسم اصطناعي $index,+96777${index.toString().padLeft(7, '0')}');
    }
    final events = <ImportProgress>[];
    final worker = ImportAnalysisWorker();
    final result = await ImportEngine.analyzeBytes(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      bytes: utf8.encode(csv.toString()),
      existing: const <ExistingEntityForDuplicate>[],
      worker: worker,
      onProgress: events.add,
    );
    expect(result.totalRows, 1200);
    expect(events.map((event) => event.phase).toSet(), <String>{
      'parse',
      'normalize',
      'deduplicate',
    });
    for (final phase in <String>['parse', 'normalize', 'deduplicate']) {
      final updates = events.where((event) => event.phase == phase).toList();
      expect(updates.length, greaterThanOrEqualTo(6));
      expect(updates.first.processed, 0);
      expect(updates.last.processed, updates.last.total);
      expect(updates.last.total, 1200);
      expect(updates.any((event) => event.processed == 200), isTrue);
      expect(
        updates.every((event) => event.processed >= 0 && event.processed <= event.total),
        isTrue,
      );
    }
    expect(events.length, lessThan(40));
    expect(worker.isRunning, isFalse);
    expect(worker.hasOpenPort, isFalse);
    _pass('worker progress emits throttled parse normalize and deduplicate updates');
  });

  test(
    'worker cancellation kills computation closes ports and leaves all DB rows untouched',
    () async {
      final db = await _openDatabase();
      try {
        final existing = await ImportRepository(db).duplicateSnapshot();
        final before = await _databaseState(db);
        final worker = ImportAnalysisWorker();
        final events = <ImportProgress>[];
        final future = ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: 'synthetic',
          rows: _rows(),
          existing: existing,
          worker: worker,
          onProgress: (progress) {
            events.add(progress);
            if (progress.phase == 'normalize' && progress.processed >= 200) {
              worker.cancel();
            }
          },
        );
        await expectLater(future, throwsA(isA<ImportAnalysisCancelled>()));
        expect(events.any((event) => event.phase == 'normalize'), isTrue);
        expect(events.any((event) => event.phase == 'deduplicate'), isFalse);
        expect(worker.isCancelled, isTrue);
        expect(worker.isRunning, isFalse);
        expect(worker.hasOpenPort, isFalse);
        final eventCount = events.length;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(events, hasLength(eventCount));
        expect(await _databaseState(db), before);

        // A new operation can run after cancellation without sharing ports or
        // accepting late messages from the killed worker.
        final retry = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: 'synthetic-retry',
          rows: _rows(1),
          existing: existing,
        );
        expect(retry.totalRows, 1);
        expect(await _databaseState(db), before);
        _pass(
          'worker cancellation kills computation closes ports and leaves all DB rows untouched',
        );
      } finally {
        await db.close();
      }
    },
  );

  test('worker timeout terminates the isolate closes ports and leaves DB rows untouched', () async {
    final db = await _openDatabase();
    try {
      final existing = await ImportRepository(db).duplicateSnapshot();
      final before = await _databaseState(db);
      final worker = ImportAnalysisWorker();
      final events = <ImportProgress>[];
      await expectLater(
        ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: 'synthetic',
          rows: _rows(),
          existing: existing,
          worker: worker,
          onProgress: events.add,
          timeout: Duration.zero,
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(worker.isRunning, isFalse);
      expect(worker.hasOpenPort, isFalse);
      final eventCount = events.length;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(events, hasLength(eventCount));
      expect(await _databaseState(db), before);
      _pass('worker timeout terminates the isolate closes ports and leaves DB rows untouched');
    } finally {
      await db.close();
    }
  });

  test('cancel during spawn and before start cannot leak a late worker', () async {
    final worker = ImportAnalysisWorker();
    final future = ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      rows: _rows(1000),
      existing: const <ExistingEntityForDuplicate>[],
      worker: worker,
    );
    final assertion = expectLater(future, throwsA(isA<ImportAnalysisCancelled>()));
    worker.cancel();
    await assertion;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(worker.isRunning, isFalse);
    expect(worker.hasOpenPort, isFalse);
    worker.cancel(); // Idempotent cleanup.

    final preCancelled = ImportAnalysisWorker()..cancel();
    await expectLater(
      ImportEngine.analyzeRows(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'synthetic',
        rows: _rows(1),
        existing: const <ExistingEntityForDuplicate>[],
        worker: preCancelled,
      ),
      throwsA(isA<ImportAnalysisCancelled>()),
    );
    expect(preCancelled.hasOpenPort, isFalse);
  });

  test('worker source errors are sanitized and always close ports', () async {
    final worker = ImportAnalysisWorker();
    await expectLater(
      ImportEngine.analyzeBytes(
        sourceType: ImportSourceType.xlsx,
        sourceLabel: 'private-source-label',
        bytes: utf8.encode('private source contents'),
        existing: const <ExistingEntityForDuplicate>[],
        worker: worker,
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'تعذر تحليل المصدر محلياً. تحقق من تنسيق الملف ثم أعد المحاولة.',
        ),
      ),
    );
    expect(worker.isRunning, isFalse);
    expect(worker.hasOpenPort, isFalse);
  });
}
