import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/identity/soft_merge_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  Future<Database> openDatabaseForTest() => databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: DatabaseSchema.create,
          onUpgrade: DatabaseSchema.upgrade,
        ),
      );

  Future<void> seedEntity(Database db, String id, String name) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('entities', <String, Object?>{
      'id': id,
      'entity_type': 'person',
      'display_name': name,
      'search_normalized': name,
      'trust_level': 'unknown',
      'is_archived': 0,
      'notes': 'ملاحظة $id',
      'created_at_utc': now,
      'updated_at_utc': now,
      'revision': 1,
    });
  }

  Future<void> seedPhone(Database db, String id, String entityId, String number) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('entity_phones', <String, Object?>{
      'id': id,
      'entity_id': entityId,
      'label': 'mobile',
      'raw_number': number,
      'normalized_e164': number,
      'phone_type': 'personal',
      'is_primary': 1,
      'is_active': 1,
      'status': 'active',
      'position': 0,
      'created_at_utc': now,
      'updated_at_utc': now,
    });
  }

  Future<void> seedThreeEntities(Database db) async {
    await seedEntity(db, 'survivor', 'الشخص الباقي');
    await seedEntity(db, 'absorbed', 'الاسم السابق');
    await seedEntity(db, 'target', 'الشخص المستلم');
    await seedPhone(db, 'shared-survivor', 'survivor', '+967700000001');
    await seedPhone(db, 'shared-absorbed', 'absorbed', '+967700000001');
    await seedPhone(db, 'move-absorbed', 'absorbed', '+967700000002');
    await db.insert('app_settings', <String, Object?>{
      'key': 'allow_append_only_rollback',
      'value': '0',
      'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
    });
    await db.insert('tags', <String, Object?>{
      'id': 'tag-a',
      'name': 'وسم اختباري',
      'slug': 'test-tag',
      'created_at_utc': DateTime.now().toUtc().toIso8601String(),
    });
    await db.insert('entity_tags', <String, Object?>{'entity_id': 'absorbed', 'tag_id': 'tag-a'});
    await db.insert('contact_aliases', <String, Object?>{
      'id': 'alias-a',
      'entity_id': 'absorbed',
      'alias_type': 'previous',
      'alias_value': 'اسم بديل',
      'recorded_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> expectRollbackFlag(Database db) async {
    final rows = await db.query('app_settings', columns: <String>['value'],
        where: "key = 'allow_append_only_rollback'");
    expect(rows.single['value'], '0');
  }

  test('merge and clean undo preserve rows and append-only audit tables with rollback flag off', () async {
    final db = await openDatabaseForTest();
    try {
      await seedThreeEntities(db);
      final mergeRepo = SoftMergeRepository(db);
      final beforeCounts = <String, int>{};
      for (final table in <String>[
        'contact_trust_history',
        'phone_identity_history',
        'phone_ownership_history',
        'timeline_events',
      ]) {
        beforeCounts[table] = (await db.rawQuery('SELECT COUNT(*) AS n FROM $table')).single['n'] as int;
      }
      await expectRollbackFlag(db);
      final mergeId = await mergeRepo.merge(survivorId: 'survivor', absorbedId: 'absorbed');
      await expectRollbackFlag(db);
      final absorbed = (await db.query('entities', where: "id = 'absorbed'")).single;
      expect(absorbed['merged_into_entity_id'], 'survivor');
      final duplicatePhone = (await db.query('entity_phones', where: "id = 'shared-absorbed'")).single;
      expect(duplicatePhone['is_active'], 0);
      expect(duplicatePhone['status'], 'archived');
      expect((await db.query('entity_phones', where: "id = 'move-absorbed'")).single['entity_id'], 'survivor');
      expect((await db.query('phone_ownership_history')).length, beforeCounts['phone_ownership_history']);
      expect((await db.query('phone_identity_history')).length, beforeCounts['phone_identity_history']);
      expect((await db.query('contact_trust_history')).length, beforeCounts['contact_trust_history']);

      await mergeRepo.undoMerge(mergeId);
      await expectRollbackFlag(db);
      expect((await db.query('entities', where: "id = 'absorbed'")).single['merged_into_entity_id'], isNull);
      expect((await db.query('entity_phones', where: "id = 'move-absorbed'")).single['entity_id'], 'absorbed');
      expect((await db.query('entity_phones', where: "id = 'shared-absorbed'")).single['is_active'], 1);
      expect((await db.query('contact_aliases', where: "id = 'alias-a'")).single['entity_id'], 'absorbed');
      expect((await db.query('entity_tags', where: "entity_id = 'absorbed'")).length, 1);
    } finally {
      await db.close();
    }
  });

  test('revision conflict restores absorbed-only data and never toggles rollback escape hatch', () async {
    final db = await openDatabaseForTest();
    try {
      await seedThreeEntities(db);
      final mergeRepo = SoftMergeRepository(db);
      final mergeId = await mergeRepo.merge(survivorId: 'survivor', absorbedId: 'absorbed');
      await expectRollbackFlag(db);
      await db.rawUpdate(
        "UPDATE entities SET notes = 'تعديل لاحق محفوظ', revision = revision + 1 WHERE id = 'survivor'",
      );
      await expectLater(
        mergeRepo.undoMerge(mergeId),
        throwsA(isA<MergeUndoConflict>()),
      );
      await expectRollbackFlag(db);
      final beforeOwnership = await db.rawQuery('SELECT COUNT(*) AS n FROM phone_ownership_history');
      final restored = await mergeRepo.restoreAbsorbedOnly(mergeId);
      await expectRollbackFlag(db);
      expect(restored.skipped, isEmpty);
      expect(restored.nonPiiSummary['skippedCount'], 0);
      expect((await db.query('entities', where: "id = 'survivor'")).single['notes'], 'تعديل لاحق محفوظ');
      expect((await db.query('entities', where: "id = 'absorbed'")).single['merged_into_entity_id'], isNull);
      expect((await db.query('entity_phones', where: "id = 'move-absorbed'")).single['entity_id'], 'absorbed');
      expect((await db.rawQuery('SELECT COUNT(*) AS n FROM phone_ownership_history')).single['n'], beforeOwnership.single['n']);
      expect((await db.query('contact_aliases', where: "id = 'alias-a'")).single['entity_id'], 'absorbed');
    } finally {
      await db.close();
    }
  });

  test('absorbed-only restore reports edited rows without exposing PII', () async {
    final db = await openDatabaseForTest();
    try {
      await seedThreeEntities(db);
      final repository = SoftMergeRepository(db);
      final mergeId = await repository.merge(survivorId: 'survivor', absorbedId: 'absorbed');
      await db.rawUpdate(
        "UPDATE entities SET notes = 'سياق شخصي لا يعاد', revision = revision + 1 WHERE id = 'survivor'",
      );
      await db.rawUpdate(
        "UPDATE entity_phones SET notes = 'edited', updated_at_utc = '2099-01-01T00:00:00.000Z' WHERE id = 'move-absorbed'",
      );
      await db.rawUpdate("UPDATE contact_aliases SET alias_value = 'اسم عدله المستخدم' WHERE id = 'alias-a'");
      await db.rawUpdate("UPDATE tags SET name = 'وسم تغير' WHERE id = 'tag-a'");
      final result = await repository.restoreAbsorbedOnly(mergeId);
      expect(result.skipped.map((item) => item.type), containsAll(<String>['phone', 'alias']));
      expect(result.skipped.map((item) => item.type), isNot(contains('tag')));
      expect(result.nonPiiSummary['skippedCount'], 2);
      final serialized = result.nonPiiSummary.toString();
      expect(serialized, isNot(contains('سياق شخصي')));
      expect(serialized, isNot(contains('+967700000002')));
      expect((await db.query('entities', where: "id = 'survivor'")).single['notes'], 'سياق شخصي لا يعاد');
      expect((await db.query('entities', where: "id = 'absorbed'")).single['merged_into_entity_id'], isNull);
    } finally {
      await db.close();
    }
  });

  test('transfer appends history with rollback flag left at zero', () async {
    final db = await openDatabaseForTest();
    try {
      await seedThreeEntities(db);
      await expectRollbackFlag(db);
      await IdentityRepository(db).transferPhone(
        phoneId: 'shared-survivor',
        toEntityId: 'target',
        reason: 'تحويل تجريبي بموافقة المستخدم',
      );
      await expectRollbackFlag(db);
      expect((await db.query('phone_ownership_history')).length, 1);
      expect((await db.query('phone_identity_history')).length, 1);
    } finally {
      await db.close();
    }
  });
}
