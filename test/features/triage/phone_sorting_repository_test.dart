import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/phone/phone_intelligence_engine.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/triage/data/phone_sorting_repository.dart';
import 'package:tawasul_pro/features/triage/domain/phone_sorting_models.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('syntax, relation, and lifecycle layers coexist; archive preserves row', () async {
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
      for (final entity in <String>['person-a', 'person-b', 'person-c']) {
        await db.insert('entities', <String, Object?>{
          'id': entity,
          'entity_type': 'person',
          'display_name': entity,
          'search_normalized': entity,
          'trust_level': 'unknown',
          'is_archived': 0,
          'notes': '',
          'created_at_utc': now,
          'updated_at_utc': now,
          'revision': 1,
        });
      }
      for (final phone in <Map<String, Object?>>[
        <String, Object?>{'id': 'archived-shared', 'entity_id': 'person-a', 'is_active': 0, 'status': 'archived'},
        <String, Object?>{'id': 'active-shared', 'entity_id': 'person-b', 'is_active': 1, 'status': 'active'},
      ]) {
        await db.insert('entity_phones', <String, Object?>{
          'id': phone['id'],
          'entity_id': phone['entity_id'],
          'label': 'mobile',
          'raw_number': '0770000001',
          'normalized_e164': '+967770000001',
          'phone_type': 'personal',
          'is_primary': 1,
          'is_active': phone['is_active'],
          'status': phone['status'],
          'position': 0,
          'created_at_utc': now,
          'updated_at_utc': now,
        });
      }
      await db.insert('entity_phones', <String, Object?>{
        'id': 'ussd-test',
        'entity_id': 'person-a',
        'label': 'other',
        'raw_number': '*123#',
        'normalized_e164': '',
        'phone_type': 'unknown',
        'is_primary': 0,
        'is_active': 1,
        'status': 'active',
        'position': 1,
        'created_at_utc': now,
        'updated_at_utc': now,
      });
      final repository = PhoneSortingRepository(db);
      final archived = (await repository.list()).singleWhere((row) => row.id == 'archived-shared');
      expect(archived.intelligence.syntaxClass, PhoneSyntaxClass.plausibleLocal);
      expect(archived.relations, contains(PhoneRelationFlag.sharedAcrossEntities));
      expect(archived.lifecycle, PhoneLifecycleStatus.archived);
      await repository.changeType('active-shared', 'work');
      expect((await db.query('entity_phones', where: "id = 'active-shared'")).single['phone_type'], 'work');
      await expectLater(repository.correctNumber('ussd-test', '*123#'), throwsFormatException);
      await repository.correctNumber('ussd-test', '*123#', ussdOverridden: true);
      final ussd = (await db.query('entity_phones', where: "id = 'ussd-test'")).single;
      expect(ussd['raw_number'], '*123#');
      expect(ussd['normalized_e164'], '');
      await repository.transfer(
        phoneId: 'active-shared',
        toEntityId: 'person-c',
        reason: 'نقل اختباري مؤكد',
      );
      expect((await db.query('entity_phones', where: "id = 'active-shared'")).single['entity_id'], 'person-c');
      expect(await db.rawQuery('SELECT * FROM phone_ownership_history'), isNotEmpty);
      expect(await db.rawQuery('SELECT * FROM phone_identity_history'), isNotEmpty);
      await repository.archive('active-shared', note: 'مؤرشف يدوياً');
      expect((await db.query('entity_phones', where: "id = 'active-shared'")).length, 1);
      expect((await db.query('entity_phones', where: "id = 'active-shared'")).single['is_active'], 0);
      final counts = await repository.counts();
      expect(counts[PhoneSortingFilter.archived], 2);
    } finally {
      await db.close();
    }
  });
}
