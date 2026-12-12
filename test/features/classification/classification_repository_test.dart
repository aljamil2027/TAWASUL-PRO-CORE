import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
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

  Future<List<String>> tagNames(dynamic database, String entityId) async {
    final rows = (await database.rawQuery(
      'SELECT t.name AS name FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id WHERE et.entity_id = ? ORDER BY t.name',
      <Object?>[entityId],
    ) as List)
        .cast<Map<String, Object?>>();
    return rows
        .map((row) => row['name'] as String? ?? '')
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> expectTagSearch(
    dynamic database,
    String entityId,
    String expected, {
    bool absent = false,
  }) async {
    final text = await DatabaseSchema.hasFts5(database)
        ? (await database.query(
            'entities_fts',
            where: 'entity_id = ?',
            whereArgs: <Object?>[entityId],
          )).single.values.whereType<String>().join(' ')
        : (await database.query(
            'entities_search_index',
            where: 'entity_id = ?',
            whereArgs: <Object?>[entityId],
          )).single['search_text'] as String? ?? '';
    if (absent) {
      expect(text, isNot(contains(expected)));
    } else {
      expect(text, contains(expected));
    }
  }

  test('workshop filters cover uncategorized, batches, prefixes, and FTS5 search', () async {
    final database = await openTestDatabase();
    try {
      final identity = IdentityRepository(database, defaultCountryCode: '+967');
      final taggedId = await identity.create(
        const EntityDraft(
          displayName: 'أحمد العملاء',
          tagNames: <String>['العملاء'],
          phones: <PhoneDraft>[PhoneDraft(rawNumber: '0777123456')],
        ),
      );
      final untaggedId = await identity.create(
        const EntityDraft(
          displayName: 'مريم بدون تصنيف',
          phones: <PhoneDraft>[PhoneDraft(rawNumber: '+9677333444')],
        ),
      );
      await identity.create(
        const EntityDraft(
          displayName: 'سالم الأصدقاء',
          tagNames: <String>['الأصدقاء'],
          phones: <PhoneDraft>[PhoneDraft(rawNumber: '+967770000111')],
        ),
      );
      final importRepository = ImportRepository(database, defaultCountryCode: '+967');
      final analysis = await ImportEngine.analyzeRows(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'batch.csv',
        existing: const <ExistingEntityForDuplicate>[],
        rows: const <ImportContactRow>[
          ImportContactRow(
            rowNumber: 1,
            displayName: 'دفعة مستوردة',
            tags: <String>['العملاء'],
            phones: <ImportPhoneValue>[
              ImportPhoneValue(
                rawNumber: '+967777555000',
                normalizedE164: '+967777555000',
                isIncomplete: false,
              ),
            ],
          ),
        ],
      );
      final jobId = await importRepository.createPreviewJob(analysis);
      await importRepository.commit(jobId, analysis);

      final repository = SqlcipherClassificationRepository(
        database,
        defaultCountryCode: '+967',
      );
      final uncategorized = await repository.list(
        const WorkshopFilter(scope: WorkshopScope.uncategorized),
      );
      expect(uncategorized, hasLength(1));
      expect(uncategorized.single.id, untaggedId);
      expect(uncategorized.single.isUncategorized, isTrue);
      expect(uncategorized.single.operatorPrefix, '+96773');

      final batch = await repository.list(
        WorkshopFilter(scope: WorkshopScope.importBatch, batchId: jobId),
      );
      expect(batch, hasLength(1));
      expect(batch.single.displayName, 'دفعة مستوردة');

      final prefix = await repository.list(
        const WorkshopFilter(scope: WorkshopScope.operatorPrefix, prefix: '+96777'),
      );
      expect(prefix, hasLength(3));
      expect(prefix.map((item) => item.operatorPrefix), everyElement('+96777'));

      final search = await repository.list(
        const WorkshopFilter(scope: WorkshopScope.ftsSearch, query: 'مريم'),
      );
      expect(search, hasLength(1));
      expect(search.single.id, untaggedId);

      final all = await repository.list(const WorkshopFilter());
      expect(all, hasLength(4));
      expect(all.map((item) => item.id), contains(taggedId));
      expect(all.any((item) => item.tagNames.isNotEmpty), isTrue);
    } finally {
      await database.close();
    }
  });

  test('assign, move, and clear are atomic and keep search rows consistent', () async {
    final database = await openTestDatabase();
    try {
      final identity = IdentityRepository(database, defaultCountryCode: '+967');
      final firstId = await identity.create(
        const EntityDraft(
          displayName: 'أحمد الأول',
          tagNames: <String>['العملاء'],
          phones: <PhoneDraft>[PhoneDraft(rawNumber: '0777123456')],
        ),
      );
      final secondId = await identity.create(
        const EntityDraft(
          displayName: 'مريم الثانية',
          phones: <PhoneDraft>[PhoneDraft(rawNumber: '0777333444')],
        ),
      );
      final repository = SqlcipherClassificationRepository(
        database,
        defaultCountryCode: '+967',
      );

      await expectLater(
        repository.applyBatch(
          entityIds: <String>[firstId],
          action: ClassificationAction.assign,
          tagName: ' ',
        ),
        throwsArgumentError,
      );
      expect(await tagNames(database, firstId), <String>['العملاء']);

      final assigned = await repository.applyBatch(
        entityIds: <String>[firstId, secondId],
        action: ClassificationAction.assign,
        tagName: 'مهم',
      );
      expect(assigned.affectedCount, 2);
      expect(await tagNames(database, firstId), containsAll(<String>['العملاء', 'مهم']));
      expect(await tagNames(database, secondId), <String>['مهم']);
      await expectTagSearch(database, firstId, 'مهم');
      await expectTagSearch(database, secondId, 'مهم');

      final moved = await repository.applyBatch(
        entityIds: <String>[firstId],
        action: ClassificationAction.move,
        tagName: 'زملاء',
      );
      expect(moved.action, ClassificationAction.move);
      expect(await tagNames(database, firstId), containsAll(<String>['العملاء', 'مهم', 'زملاء']));
      await expectTagSearch(database, firstId, 'زملاء');
      await expectTagSearch(database, firstId, 'العملاء');

      final cleared = await repository.applyBatch(
        entityIds: <String>[secondId],
        action: ClassificationAction.clear,
      );
      expect(cleared.affectedCount, 1);
      expect(await tagNames(database, secondId), isEmpty);
      await expectTagSearch(database, secondId, 'مهم', absent: true);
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
