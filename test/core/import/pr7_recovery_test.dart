import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/duplicate_intelligence_engine.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_recovery.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/triage/data/phone_sorting_repository.dart';
import 'package:tawasul_pro/features/triage/domain/phone_sorting_models.dart';

void main() {
  setUpAll(sqfliteFfiInit);
  test('bogus shared key is not Tier 1', () async {
    final result = await const DuplicateIntelligenceEngine().analyze([
      for (final id in ['a', 'b'])
        DuplicateCandidateInput(id: id, displayName: id, normalizedPhones: const ['+9678664065154']),
    ]);
    expect(result.candidates.where((c) => c.tier == DuplicateTier.tier1ExactPhone), isEmpty);
    // ignore: avoid_print
    print('PR7_TEST_PASS exact_identity');
  });

  test('canonical fingerprint ignores metadata but preserves occurrences and emails', () {
    const first = ImportContactRow(rowNumber: 1, displayName: 'أ', emails: ['a@example.invalid']);
    const second = ImportContactRow(rowNumber: 2, displayName: 'أ', emails: ['a@example.invalid'], notes: 'x');
    const third = ImportContactRow(rowNumber: 1, displayName: 'أ', emails: ['b@example.invalid']);
    expect(sourceFingerprint(first), sourceFingerprint(second));
    expect(sourceFingerprint(first), isNot(sourceFingerprint(third)));
    final keys = SourceOccurrences();
    expect(keys.next(first), isNot(keys.next(second)));
  });

  test('recover a legacy VCF without decisions and roll back only the recovery', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(
      version: DatabaseSchema.version, onCreate: DatabaseSchema.create,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
    ));
    addTearDown(db.close);
    final repository = ImportRepository(db);
    final vcf = StringBuffer();
    void card(String name, [String? number]) {
      vcf.writeln('BEGIN:VCARD\nVERSION:3.0\nFN:$name');
      if (number != null) vcf.writeln('TEL:$number');
      vcf.writeln('END:VCARD');
    }
    for (var i = 0; i < 3906; i++) { card('A$i', '+967${770100000 + i}'); }
    for (var i = 0; i < 347; i++) { card('B$i'); }
    for (var i = 0; i < 26; i++) { card('C$i', '${77100000 + i}'); }
    for (var i = 0; i < 14; i++) { card('D$i', '*${100 + i}#'); }
    for (var i = 0; i < 40; i++) { card('E$i', '+967${770100000 + i}'); }
    Future<ImportAnalysis> parse(List<ExistingEntityForDuplicate> existing) => ImportEngine.analyzeBytes(
        sourceType: ImportSourceType.vcf, sourceLabel: 'fixture.vcf', bytes: utf8.encode(vcf.toString()), existing: existing);
    final original = (await parse([])).withPendingReviewsSkipped();
    final old = await repository.createPreviewJob(original);
    // Seed the shipped journal explicitly. Calling the corrected commit path
    // here would no longer reproduce a legacy job that skipped 387 rows.
    const now = '2026-01-01T00:00:00Z';
    for (final chunk in ImportSqlLimits.chunkValues(original.candidates)) {
      final batch = db.batch();
      for (final candidate in chunk) {
        final row = candidate.row;
        final id = candidate.candidateId;
        final created = candidate.classification == ImportClassification.newRecord;
        if (created) {
          batch.insert('entities', {
            'id': id, 'entity_type': 'person', 'display_name': row.displayName,
            'search_normalized': row.displayName, 'created_at_utc': now, 'updated_at_utc': now,
          });
          batch.insert('entity_phones', {
            'id': id, 'entity_id': id, 'raw_number': row.phones.single.rawNumber,
            'normalized_e164': row.phones.single.normalizedE164, 'created_at_utc': now, 'updated_at_utc': now,
          });
        }
        batch.insert('import_job_items', {
          'id': id, 'job_id': old, 'action': created ? 'inserted' : 'skipped',
          'entity_id': created ? id : null, 'created_at_utc': now,
        });
      }
      await batch.commit(noResult: true);
    }
    await db.update('import_jobs', {
      'status': 'committed', 'inserted_count': 3906, 'skipped_count': 427,
      'duplicate_skipped_count': 40, 'flagged_count': 387, 'committed_at_utc': now,
    }, where: 'id = ?', whereArgs: [old]);
    Future<int> count(String table) async => (await db.rawQuery('SELECT count(*) AS n FROM $table')).single['n'] as int;
    expect(await count('entities'), 3906);
    expect(await count('number_triage_items'), 387);
    Future<ImportAnalysis> preview() async {
      final existing = await repository.duplicateSnapshot();
      return repository.prepare(await parse(existing), existing);
    }
    final plan = await preview();
    expect(plan.hasActionableDecisions, isTrue);
    expect(plan.alreadyImported, 3906);
    expect(plan.reviewCount, 0);
    final ready = plan.withPendingReviewsSkipped();
    expect(ready.hasUnresolvedReview, isFalse);
    final job = await repository.createPreviewJob(plan);
    await repository.commit(job, ready);
    final created = (await repository.findJob(job))!.insertedCount;
    final triage = await count("number_triage_items WHERE status='pending' AND issue_type='service_code'");
    final skipped = (await db.rawQuery("SELECT count(*) AS n FROM import_job_items WHERE job_id=? AND action='skipped' AND entity_id IS NOT NULL", [job])).single['n'] as int;
    expect([created, triage, skipped], [373, 14, 3946]);
    expect(created + triage + skipped, ready.totalRows);
    expect(await count('entities'), 4279);
    expect(await count('number_triage_items'), 387);
    expect(await count("number_triage_items WHERE status='promoted' AND entity_id IS NOT NULL"), 373);
    expect((await PhoneSortingRepository(db).counts())[PhoneSortingFilter.incomplete], 26);
    expect((await preview()).createCount, 0);
    await repository.rollback(job);
    expect(await count('entities'), 3906);
    expect(await count("number_triage_items WHERE status='pending' AND entity_id IS NULL"), 387);
    expect(await count("app_settings WHERE key='allow_append_only_rollback' AND value='0'"), 1);
    await repository.rollback(old);
    expect(await count('number_triage_items'), 387);
    // ignore: avoid_print
    print('PR7_RECOVERY_REIMPORT created=$created triage=$triage skipped=$skipped sourceRows=${ready.totalRows} invariant=true');
    // ignore: avoid_print
    print('PR7_TEST_PASS recovery');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
