import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/identity/soft_merge_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/storage/search_index_sync.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
import 'package:tawasul_pro/features/contacts/data/duplicate_intelligence_repository.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/triage/data/number_triage_repository.dart';
import 'package:tawasul_pro/features/triage/data/phone_sorting_repository.dart';
import 'package:tawasul_pro/features/triage/domain/triage_models.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('soft-merged rows are invisible to list, FTS, stats, import, triage, duplicate, and phone readers', () async {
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
      final now = DateTime.now().toUtc().toIso8601String();
      for (final (id, name) in <(String, String)>[
        ('visible', 'الاسم الباقي'),
        ('absorbed', 'الاسم المدمج'),
      ]) {
        await db.insert('entities', <String, Object?>{
          'id': id,
          'entity_type': 'person',
          'display_name': name,
          'search_normalized': name,
          'trust_level': 'unknown',
          'is_archived': 0,
          'notes': '',
          'created_at_utc': now,
          'updated_at_utc': now,
          'revision': 1,
        });
      }
      await db.insert('entity_phones', <String, Object?>{
        'id': 'phone-visible',
        'entity_id': 'visible',
        'label': 'mobile',
        'raw_number': '0770000001',
        'normalized_e164': '+967770000001',
        'phone_type': 'personal',
        'is_primary': 1,
        'is_active': 1,
        'status': 'active',
        'position': 0,
        'created_at_utc': now,
        'updated_at_utc': now,
      });
      await db.insert('entity_phones', <String, Object?>{
        'id': 'phone-absorbed',
        'entity_id': 'absorbed',
        'label': 'mobile',
        'raw_number': '0770000002',
        'normalized_e164': '+967770000002',
        'phone_type': 'personal',
        'is_primary': 1,
        'is_active': 1,
        'status': 'active',
        'position': 0,
        'created_at_utc': now,
        'updated_at_utc': now,
      });
      await db.insert('number_triage_items', <String, Object?>{
        'id': 'triage-absorbed',
        'source_type': 'csv',
        'source_label': 'synthetic.csv',
        'source_candidate_id': 'synthetic-row',
        'display_name': 'عنصر مرتبط بالسجل المدمج',
        'raw_number': '123456',
        'normalized_e164': '',
        'issue_type': 'incomplete_phone',
        'status': 'pending',
        'entity_id': 'absorbed',
        'created_at_utc': now,
      });
      await SearchIndexSynchronizer.refresh(db, <String>['visible', 'absorbed']);
      await SoftMergeRepository(db).merge(survivorId: 'visible', absorbedId: 'absorbed');

      final identity = IdentityRepository(db);
      expect(await identity.count(), 1);
      expect(await identity.findById('absorbed'), isNull);
      expect(await identity.search('الاسم المدمج'), isEmpty);
      expect((await identity.search('', includeArchived: true)).map((item) => item.id), <String>['visible']);

      final duplicateSnapshot = await ImportRepository(db).duplicateSnapshot();
      expect(duplicateSnapshot.map((item) => item.id), <String>['visible']);
      final workshop = await SqlcipherClassificationRepository(db).list(const WorkshopFilter());
      expect(workshop.map((item) => item.id), <String>['visible']);
      expect(await SqlcipherNumberTriageRepository(db).list(TriageIssueFilter.all), isEmpty);

      final duplicateReview = await DuplicateIntelligenceRepository(db).analyze();
      expect(duplicateReview.entities.keys, <String>['visible']);
      final phones = await PhoneSortingRepository(db).list();
      expect(phones.map((item) => item.entityId).toSet(), <String>{'visible'});
      expect(phones.any((item) => item.relations.isNotEmpty), isFalse);
    } finally {
      await db.close();
    }
  });
}
