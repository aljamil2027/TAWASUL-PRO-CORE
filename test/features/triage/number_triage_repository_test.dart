import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/triage/data/number_triage_repository.dart';
import 'package:tawasul_pro/features/triage/domain/triage_models.dart';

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

  ImportAnalysis flaggedAnalysis() {
    return ImportAnalysis(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'flagged.csv',
      elapsedMilliseconds: 1,
      candidates: <ImportCandidate>[
        ImportCandidate(
          candidateId: 'incomplete',
          row: ImportContactRow(
            rowNumber: 1,
            displayName: 'ناقص',
            notes: 'يحتاج رمز الدولة',
            phones: const <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '12345',
                normalizedE164: '',
                isIncomplete: true,
                incompleteReason: 'أرقام قليلة',
              ),
            ],
          ),
          classification: ImportClassification.incompletePhone,
          matches: const <DuplicateMatch>[],
          decision: ImportDecision.skip,
        ),
        ImportCandidate(
          candidateId: 'service',
          row: ImportContactRow(
            rowNumber: 2,
            displayName: 'كود خدمة',
            phones: const <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '*500#',
                normalizedE164: '',
                isIncomplete: false,
                isServiceCode: true,
              ),
            ],
          ),
          classification: ImportClassification.serviceCode,
          matches: const <DuplicateMatch>[],
          decision: ImportDecision.skip,
        ),
        const ImportCandidate(
          candidateId: 'no-phone',
          row: ImportContactRow(rowNumber: 3, displayName: 'بدون رقم'),
          classification: ImportClassification.noPhone,
          matches: <DuplicateMatch>[],
          decision: ImportDecision.skip,
        ),
        ImportCandidate(
          candidateId: 'ambiguous',
          row: ImportContactRow(
            rowNumber: 4,
            displayName: 'اسم مشابه',
            phones: const <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '0777000111',
                normalizedE164: '+967777000111',
                isIncomplete: false,
              ),
            ],
          ),
          classification: ImportClassification.possibleDuplicate,
          matches: const <DuplicateMatch>[
            DuplicateMatch(
              existingDisplayName: 'اسم قريب',
              reason: DuplicateMatchReason.similarName,
              confidenceScore: 0.8,
            ),
          ],
          decision: ImportDecision.review,
        ),
      ],
    );
  }

  Future<void> expectSearchRow(dynamic database, String entityId, String expected) async {
    if (await DatabaseSchema.hasFts5(database)) {
      final rows = await database.query(
        'entities_fts',
        where: 'entity_id = ?',
        whereArgs: <Object?>[entityId],
      );
      expect(rows, hasLength(1));
      expect(rows.single.values.whereType<String>().join(' '), contains(expected));
      return;
    }
    final rows = await database.query(
      'entities_search_index',
      where: 'entity_id = ?',
      whereArgs: <Object?>[entityId],
    );
    expect(rows, hasLength(1));
    expect(rows.single['search_text'] as String? ?? '', contains(expected));
  }

  test('flagged import rows are filterable and promotion applies the default country code', () async {
    final database = await openTestDatabase();
    try {
      final analysis = flaggedAnalysis();
      final importRepository = ImportRepository(database, defaultCountryCode: '+967');
      await importRepository.createPreviewJob(analysis);
      final repository = SqlcipherNumberTriageRepository(
        database,
        defaultCountryCode: '+967',
      );

      final all = await repository.list(TriageIssueFilter.all);
      expect(all, hasLength(4));
      expect(await repository.pendingCount(), 4);
      expect(
        await repository.list(TriageIssueFilter.serviceCode),
        hasLength(1),
      );
      expect(
        (await repository.list(TriageIssueFilter.incompletePhone)).single.issueType,
        TriageIssueType.incompletePhone,
      );

      final incomplete = all.firstWhere(
        (item) => item.issueType == TriageIssueType.incompletePhone,
      );
      final entityId = await repository.promote(
        incomplete.id,
        editedRawNumber: '0777123456',
      );
      final phones = await database.query(
        'entity_phones',
        where: 'entity_id = ? AND is_active = 1',
        whereArgs: <Object?>[entityId],
      );
      expect(phones.single['normalized_e164'], '+967777123456');
      expect(
        (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[entityId])).single['display_name'],
        'ناقص',
      );
      final promotedRow = (await database.query(
        'number_triage_items',
        where: 'id = ?',
        whereArgs: <Object?>[incomplete.id],
      )).single;
      expect(promotedRow['status'], 'promoted');
      expect(promotedRow['entity_id'], entityId);
      await expectSearchRow(database, entityId, 'ناقص');

      expect(await repository.pendingCount(), 3);
      expect(
        await repository.list(TriageIssueFilter.incompletePhone),
        isEmpty,
      );
    } finally {
      await database.close();
    }
  });

  test('invalid edits stay pending and bulk deletion cleans orphan search rows', () async {
    final database = await openTestDatabase();
    try {
      final importRepository = ImportRepository(database, defaultCountryCode: '+967');
      await importRepository.createPreviewJob(flaggedAnalysis());
      final repository = SqlcipherNumberTriageRepository(
        database,
        defaultCountryCode: '+967',
      );
      final service = (await repository.list(TriageIssueFilter.serviceCode)).single;

      await expectLater(
        repository.promote(service.id, editedRawNumber: '123'),
        throwsFormatException,
      );
      expect(
        (await repository.list(TriageIssueFilter.serviceCode)).single.status,
        TriageItemStatus.pending,
      );

      if (await DatabaseSchema.hasFts5(database)) {
        await database.insert('entities_fts', <String, Object?>{
          'entity_id': 'orphan-triage-row',
          'display_name': 'سجل محذوف',
          'nickname': '',
          'organization_name': '',
          'city': '',
          'notes': '',
          'tags': '',
        });
      }
      final junkIds = (await repository.list(TriageIssueFilter.all))
          .where(
            (item) =>
                item.issueType == TriageIssueType.serviceCode ||
                item.issueType == TriageIssueType.noPhone,
          )
          .map((item) => item.id)
          .toList(growable: false);
      final deleted = await repository.deleteMany(junkIds);
      expect(deleted, 2);
      expect(await repository.pendingCount(), 2);
      expect(
        await repository.list(TriageIssueFilter.serviceCode),
        isEmpty,
      );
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

  test('an unlinked imported number can be attached to an existing person', () async {
    final database = await openTestDatabase();
    try {
      await ImportRepository(database, defaultCountryCode: '+967').createPreviewJob(flaggedAnalysis());
      final now = DateTime.now().toUtc().toIso8601String();
      await database.insert('entities', <String, Object?>{
        'id': 'existing-person',
        'entity_type': 'person',
        'display_name': 'شخص موجود',
        'search_normalized': 'شخص موجود',
        'trust_level': 'unknown',
        'is_archived': 0,
        'notes': '',
        'created_at_utc': now,
        'updated_at_utc': now,
        'revision': 1,
      });
      final repository = SqlcipherNumberTriageRepository(database);
      final incomplete = (await repository.list(TriageIssueFilter.incompletePhone)).single;
      await repository.linkToExisting(
        incomplete.id,
        'existing-person',
        editedRawNumber: '0777123456',
      );
      final phone = (await database.query(
        'entity_phones',
        where: "entity_id = 'existing-person'",
      )).single;
      expect(phone['raw_number'], '0777123456');
      expect(phone['normalized_e164'], '+967777123456');
      expect((await database.query('phone_ownership_history')).length, 1);
      expect((await database.query('phone_identity_history')).length, 1);
      expect((await database.query('timeline_events', where: "event_type = 'triage_number_linked'")).length, 1);
      expect((await repository.list(TriageIssueFilter.incompletePhone)), isEmpty);
    } finally {
      await database.close();
    }
  });
}
