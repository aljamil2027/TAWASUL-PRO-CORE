import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('soft-merge additions are idempotent and never rebuild existing entities', () async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onCreate: DatabaseSchema.create,
        onUpgrade: DatabaseSchema.upgrade,
      ),
    );
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      await db.insert('entities', <String, Object?>{
        'id': 'kept',
        'entity_type': 'person',
        'display_name': 'سجل باقٍ',
        'search_normalized': 'سجل باق',
        'trust_level': 'unknown',
        'is_archived': 0,
        'notes': 'بيانات أصلية',
        'created_at_utc': now,
        'updated_at_utc': now,
        'revision': 1,
      });
      await db.transaction<void>((transaction) async {
        await DatabaseSchema.ensureSoftMergeSchema(transaction);
        await DatabaseSchema.ensureSoftMergeSchema(transaction);
      });
      final columns = (await db.rawQuery('PRAGMA table_info(entities)'))
          .map((row) => row['name'])
          .toSet();
      expect(columns, contains('merged_into_entity_id'));
      expect(
        (await db.query('entities', where: "id = 'kept'" )).single['notes'],
        'بيانات أصلية',
      );
      final historyTables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'contact_merge_history'",
      );
      expect(historyTables, hasLength(1));
    } finally {
      await db.close();
    }
  });
}
