import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

import '../../support/import_first_fixture.dart';

void _pass(String name) {
  // Test labels/counts only, emitted after assertions. No contact data.
  // ignore: avoid_print
  print('IMPORT_TEST_PASS test/core/import/import_phone_only_gating_test.dart: $name');
}

ImportContactRow _row(int number, String name, String phone) => ImportContactRow(
  rowNumber: number,
  displayName: name,
  phones: <ImportPhoneValue>[ImportParsers.phoneValue(phone)],
);

void main() {
  setUpAll(sqfliteFfiInit);

  for (final count in <int>[4333, 5000]) {
    test('empty DB $count skewed Arabic VCF and device imports default createNew', () async {
      final contacts = importFirstSkewedContacts(count);
      expect(
        contacts.every((contact) => !RegExp(r'[0-9٠-٩۰-۹]').hasMatch(contact.displayName)),
        isTrue,
      );
      final vcf = await ImportEngine.analyzeBytes(
        sourceType: ImportSourceType.vcf,
        sourceLabel: 'جهات الاتصال.vcf',
        bytes: importFirstVcfBytes(contacts),
        existing: const <ExistingEntityForDuplicate>[],
      );
      final device = await ImportEngine.analyzeDeviceContacts(
        sourceLabel: 'synthetic',
        contacts: contacts,
        existing: const <ExistingEntityForDuplicate>[],
      );
      for (final analysis in <ImportAnalysis>[vcf, device]) {
        expect(analysis.totalRows, count);
        expect(analysis.createCount, count);
        expect(analysis.reviewCount, 0);
        expect(analysis.hasUnresolvedReview, isFalse);
        expect(analysis.hasActionableDecisions, isTrue);
        expect(analysis.exactDuplicateCount, 0);
        expect(analysis.possibleDuplicateCount, 0);
        expect(
          analysis.candidates.every((candidate) => candidate.decision == ImportDecision.createNew),
          isTrue,
        );
        expect(analysis.candidates.every((candidate) => candidate.matches.isEmpty), isTrue);
        expect(analysis.postImportReviewCount, greaterThan(0));
        expect(analysis.metrics.skippedBucketCount, greaterThan(0));
        expect(analysis.metrics.comparisons, lessThanOrEqualTo(40 * count));
        expect(analysis.withPendingReviewsSkipped(), same(analysis));
      }
      _pass('empty DB $count skewed Arabic VCF and device imports default createNew');
    });
  }

  test(
    'phone-only gating populated DB keeps name-only rows actionable and phones reviewable',
    () async {
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: DatabaseSchema.version,
          onConfigure: (database) async => database.execute('PRAGMA foreign_keys = ON'),
          onCreate: DatabaseSchema.create,
          onUpgrade: DatabaseSchema.upgrade,
        ),
      );
      try {
        const now = '2026-12-12T00:00:00Z';
        await db.insert('entities', <String, Object?>{
          'id': 'existing',
          'entity_type': 'person',
          'display_name': 'محمد عبدالله',
          'search_normalized': 'محمد عبدالله',
          'trust_level': 'unknown',
          'is_archived': 0,
          'notes': 'synthetic sentinel',
          'revision': 1,
          'created_at_utc': now,
          'updated_at_utc': now,
        });
        await db.insert('entity_phones', <String, Object?>{
          'id': 'existing-phone',
          'entity_id': 'existing',
          'label': 'mobile',
          'raw_number': '0777123456',
          'normalized_e164': '+967777123456',
          'is_active': 1,
          'position': 0,
          'created_at_utc': now,
          'updated_at_utc': now,
        });
        final repository = ImportRepository(db);
        final analysis = await ImportEngine.analyzeRows(
          sourceType: ImportSourceType.csv,
          sourceLabel: 'synthetic',
          existing: await repository.duplicateSnapshot(),
          rows: <ImportContactRow>[
            _row(1, 'محمد عبدالله', '+967733000001'),
            _row(2, 'محمد عبد الله', '+967733000002'),
            _row(3, 'محمد صالح', '+967733000003'),
            _row(4, 'اسم آخر', '٠٠٩٦٧٧٧٧١٢٣٤٥٦'),
            _row(5, 'داخل الملف', '00967733000001'),
          ],
        );
        expect(analysis.createCount, 3);
        expect(analysis.reviewCount, 2);
        expect(analysis.exactDuplicateCount, 2);
        expect(analysis.hasActionableDecisions, isTrue);
        expect(analysis.possibleDuplicateCount, 0);
        for (final candidate in analysis.candidates.take(3)) {
          expect(candidate.decision, ImportDecision.createNew);
          expect(candidate.classification, ImportClassification.newRecord);
          expect(candidate.matches, isEmpty);
        }
        expect(analysis.candidates.first.postImportReviewSuggested, isTrue);
        expect(analysis.candidates[1].postImportReviewSuggested, isTrue);
        final databaseMatch = analysis.candidates[3];
        expect(databaseMatch.decision, ImportDecision.review);
        expect(databaseMatch.primaryMatch!.existingEntityId, 'existing');
        expect(databaseMatch.primaryMatch!.matchingE164, '+967777123456');
        expect(analysis.candidates[4].primaryMatch!.isIntraFile, isTrue);
        expect(
          analysis.candidates
              .expand((candidate) => candidate.matches)
              .every((match) => match.reason == DuplicateMatchReason.exactE164),
          isTrue,
        );

        final job = await repository.createPreviewJob(analysis);
        final persistedMatches = await db.query('duplicate_candidates');
        expect(persistedMatches, hasLength(2));
        expect(persistedMatches.every((match) => match['match_reason'] == 'exact_e164'), isTrue);
        final ready = analysis.withPendingReviewsSkipped();
        expect(ready.reviewCount, 0);
        expect(ready.createCount, 3);
        expect(ready.skipCount, 2);
        expect(analysis.reviewCount, 2); // Preview remains independently editable.
        await repository.commit(job, ready);
        expect(await db.query('entities'), hasLength(4));
        expect(await db.query('entity_phones'), hasLength(4));
        expect((await repository.findJob(job))!.insertedCount, 3);
        expect((await repository.findJob(job))!.skippedCount, 2);
        expect((await repository.findJob(job))!.mergedCount, 0);
        final existing = (await db.query(
          'entities',
          where: 'id = ?',
          whereArgs: <Object?>['existing'],
        )).single;
        expect(existing['notes'], 'synthetic sentinel');
        expect(existing['revision'], 1);
        expect(existing['merged_into_entity_id'], isNull);
        await repository.rollback(job);
        final activeAfterRollback = await db.query(
          'entities',
          where: 'is_archived = 0',
        );
        expect(activeAfterRollback, hasLength(1));
        expect(activeAfterRollback.single['id'], 'existing');
        expect(await db.query('entities', where: 'is_archived = 1'), hasLength(3));
        _pass(
          'phone-only gating populated DB keeps name-only rows actionable and phones reviewable',
        );
      } finally {
        await db.close();
      }
    },
  );

  test('service invalid and no-number rows skip without gating usable mixed contacts', () async {
    final analysis = await ImportEngine.analyzeDeviceContacts(
      sourceLabel: 'synthetic',
      existing: const <ExistingEntityForDuplicate>[
        ExistingEntityForDuplicate(
          id: 'invalid-identity',
          displayName: 'اصطناعي',
          normalizedName: '',
          normalizedPhones: <String>['+967123'],
        ),
      ],
      contacts: const <DeviceContactInput>[
        DeviceContactInput(
          displayName: 'خدمة',
          phones: <ImportPhoneInput>[ImportPhoneInput(number: '*122#')],
        ),
        DeviceContactInput(
          displayName: 'ناقص',
          phones: <ImportPhoneInput>[ImportPhoneInput(number: '123')],
        ),
        DeviceContactInput(
          displayName: 'غير صالح',
          phones: <ImportPhoneInput>[ImportPhoneInput(number: 'abc')],
        ),
        DeviceContactInput(displayName: 'بدون رقم'),
        DeviceContactInput(
          displayName: 'مختلط',
          phones: <ImportPhoneInput>[
            ImportPhoneInput(number: '+967733000003'),
            ImportPhoneInput(number: '123'),
            ImportPhoneInput(number: '*122#'),
          ],
        ),
      ],
    );
    expect(analysis.skipCount, 4);
    expect(analysis.reviewCount, 0);
    expect(analysis.createCount, 1);
    expect(analysis.hasActionableDecisions, isTrue);
    expect(analysis.exactDuplicateCount, 0);
    expect(
      analysis.candidates.take(4).every((candidate) => candidate.decision == ImportDecision.skip),
      isTrue,
    );
    expect(analysis.candidates.last.decision, ImportDecision.createNew);
    expect(analysis.candidates.last.row.phones.where((phone) => phone.isUsable), hasLength(1));
    expect(
      analysis.candidates.last.row.phones.where((phone) => phone.normalizedE164.isNotEmpty),
      hasLength(1),
    );
    expect(analysis.candidates[1].row.phones.single.normalizedE164, isEmpty);
    expect(analysis.candidates[1].row.phones.single.isIncomplete, isTrue);
  });
}
