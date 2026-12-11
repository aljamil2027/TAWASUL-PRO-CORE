import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  Future<Database> openTestDatabase() {
    return databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: DatabaseSchema.create,
        onUpgrade: DatabaseSchema.upgrade,
      ),
    );
  }

  Future<String> seedExisting(Database database) {
    final identity = IdentityRepository(database, defaultCountryCode: '+967');
    return identity.create(
      const EntityDraft(
        displayName: 'السجل الأصلي',
        notes: 'ملاحظة قديمة',
        tagNames: <String>['العملاء'],
        phones: <PhoneDraft>[
          PhoneDraft(rawNumber: '0777123456', isPrimary: true),
        ],
      ),
    );
  }

  Future<List<String>> activePhones(dynamic database, String entityId) async {
    final rows = (await database.rawQuery(
      'SELECT normalized_e164 FROM entity_phones WHERE entity_id = ? AND is_active = 1 ORDER BY position',
      <Object?>[entityId],
    ) as List)
        .cast<Map<String, Object?>>();
    return rows
        .map((row) => row['normalized_e164'] as String? ?? '')
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<String>> tagNames(dynamic database, String entityId) async {
    final rows = (await database.rawQuery(
      'SELECT t.name AS name FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id WHERE et.entity_id = ?',
      <Object?>[entityId],
    ) as List)
        .cast<Map<String, Object?>>();
    return rows
        .map((row) => row['name'] as String? ?? '')
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  Future<ImportAnalysis> duplicateAnalysis(
    ImportRepository repository,
    ImportContactRow row,
  ) {
    return repository.duplicateSnapshot().then(
          (existing) => ImportEngine.analyzeRows(
            sourceType: ImportSourceType.csv,
            sourceLabel: 'resolution.csv',
            rows: <ImportContactRow>[row],
            existing: existing,
          ),
        );
  }

  ImportContactRow incomingRow() {
    return ImportContactRow(
      rowNumber: 2,
      displayName: 'الاسم الوارد',
      organization: 'جهة واردة',
      notes: 'ملاحظة جديدة',
      tags: const <String>['الأصدقاء'],
      phones: const <ImportPhoneValue>[
        ImportPhoneValue(
          rawNumber: '0777123456',
          normalizedE164: '+967777123456',
          isIncomplete: false,
        ),
        ImportPhoneValue(
          rawNumber: '+967777999888',
          normalizedE164: '+967777999888',
          isIncomplete: false,
        ),
      ],
    );
  }

  test('canonical phones detect intra-batch and existing-DB duplicates', () async {
    final database = await openTestDatabase();
    try {
      final existingId = await seedExisting(database);
      final repository = ImportRepository(database, defaultCountryCode: '+967');
      final existing = await repository.duplicateSnapshot();
      final analysis = await ImportEngine.analyzeRows(
        sourceType: ImportSourceType.vcf,
        sourceLabel: 'mixed.vcf',
        existing: existing,
        rows: const <ImportContactRow>[
          ImportContactRow(
            rowNumber: 1,
            displayName: 'شخص جديد',
            phones: <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '0777555000',
                normalizedE164: '+967777555000',
                isIncomplete: false,
              ),
            ],
          ),
          ImportContactRow(
            rowNumber: 2,
            displayName: 'نفس الرقم داخل الملف',
            phones: <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '+967777555000',
                normalizedE164: '+967777555000',
                isIncomplete: false,
              ),
            ],
          ),
          ImportContactRow(
            rowNumber: 3,
            displayName: 'تطابق قاعدة البيانات',
            phones: <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '0777123456',
                normalizedE164: '+967777123456',
                isIncomplete: false,
              ),
            ],
          ),
        ],
      );

      expect(analysis.newCount, 1);
      expect(analysis.exactDuplicateCount, 2);
      expect(analysis.duplicateCount, 2);
      expect(analysis.candidates[1].primaryMatch?.isIntraFile, isTrue);
      expect(analysis.candidates[1].primaryMatch?.existingEntityId, isNull);
      expect(analysis.candidates[2].primaryMatch?.existingEntityId, existingId);
      expect(analysis.breakdown.duplicatesSkipped, 0);
      expect(analysis.breakdown.invalidFlagged, 0);
    } finally {
      await database.close();
    }
  });

  test('skip keeps the existing SQLCipher record untouched', () async {
    final database = await openTestDatabase();
    try {
      final existingId = await seedExisting(database);
      final repository = ImportRepository(database, defaultCountryCode: '+967');
      final analysis = await duplicateAnalysis(repository, incomingRow());
      final decided = analysis.withDecisions(
        analysis.candidates.map((candidate) => candidate.candidateId),
        ImportDecision.skip,
      );
      final jobId = await repository.createPreviewJob(decided);
      await repository.commit(jobId, decided);
      final job = (await repository.findJob(jobId))!;

      expect(job.skippedCount, 1);
      expect(job.duplicateSkippedCount, 1);
      expect(job.insertedCount, 0);
      expect(job.mergedCount, 0);
      expect(job.overwrittenCount, 0);
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[existingId])).single['notes'],
        'ملاحظة قديمة',
      );
      expect(await tagNames(database, existingId), <String>['العملاء']);
      expect(await activePhones(database, existingId), <String>['+967777123456']);
    } finally {
      await database.close();
    }
  });

  test('merge fills missing notes and links incoming tags', () async {
    final database = await openTestDatabase();
    try {
      final existingId = await seedExisting(database);
      final repository = ImportRepository(database, defaultCountryCode: '+967');
      final analysis = await duplicateAnalysis(repository, incomingRow());
      final decided = analysis.withDecisions(
        analysis.candidates.map((candidate) => candidate.candidateId),
        ImportDecision.merge,
      );
      final jobId = await repository.createPreviewJob(decided);
      var lastProgress = 0;
      await repository.commit(
        jobId,
        decided,
        onProgress: (progress) => lastProgress = progress.processed,
      );
      final job = (await repository.findJob(jobId))!;

      expect(lastProgress, decided.totalRows);
      expect(job.mergedCount, 1);
      expect(job.overwrittenCount, 0);
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[existingId])).single['notes'],
        contains('ملاحظة جديدة'),
      );
      expect(await tagNames(database, existingId), containsAll(<String>['العملاء', 'الأصدقاء']));
      expect(await activePhones(database, existingId), contains('+967777999888'));
    } finally {
      await database.close();
    }
  });

  test('overwrite replaces fields and rollback restores the original snapshot', () async {
    final database = await openTestDatabase();
    try {
      final existingId = await seedExisting(database);
      final repository = ImportRepository(database, defaultCountryCode: '+967');
      final analysis = await duplicateAnalysis(repository, incomingRow());
      final decided = analysis.withDecisions(
        analysis.candidates.map((candidate) => candidate.candidateId),
        ImportDecision.overwrite,
      );
      final jobId = await repository.createPreviewJob(decided);
      await repository.commit(jobId, decided);
      final job = (await repository.findJob(jobId))!;

      expect(job.overwrittenCount, 1);
      expect(job.breakdown.duplicatesOverwritten, 1);
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[existingId])).single['display_name'],
        'الاسم الوارد',
      );
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[existingId])).single['notes'],
        'ملاحظة جديدة',
      );
      expect(await tagNames(database, existingId), <String>['الأصدقاء']);
      expect(await activePhones(database, existingId), contains('+967777999888'));

      await repository.rollback(jobId);
      expect((await repository.findJob(jobId))!.status, ImportJobStatus.rolledBack);
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[existingId])).single['display_name'],
        'السجل الأصلي',
      );
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[existingId])).single['notes'],
        'ملاحظة قديمة',
      );
      expect(await tagNames(database, existingId), <String>['العملاء']);
      expect(await activePhones(database, existingId), <String>['+967777123456']);
      if (await DatabaseSchema.hasFts5(database)) {
        final orphans = await database.rawQuery(
          'SELECT entity_id FROM entities_fts WHERE entity_id NOT IN (SELECT id FROM entities)',
        );
        expect(orphans, isEmpty);
      }
    } finally {
      await database.close();
    }
  });
}
