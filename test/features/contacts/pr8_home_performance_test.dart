import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/contacts/data/contacts_repository.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('4280 contacts: bounded dashboard projection and batched listing', () async {
    final database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: DatabaseSchema.version,
        onCreate: DatabaseSchema.create, onUpgrade: DatabaseSchema.upgrade),
    );
    try {
      final batch = database.batch();
      for (var i = 0; i < 4280; i++) {
        batch.insert('entities', <String, Object?>{
          'id': 'fixture-$i', 'entity_type': 'person', 'display_name': 'جهة $i',
          'search_normalized': 'جهة $i', 'trust_level': 'unknown',
          'is_archived': 0, 'created_at_utc': '2026-01-01T00:00:00Z',
          'updated_at_utc': '2026-01-01T00:00:00Z',
        });
      }
      await batch.commit(noResult: true);
      final repository = ContactsRepository(database);
      final timer = Stopwatch()..start();
      final count = await repository.count();
      final countMs = timer.elapsedMilliseconds;
      timer.reset();
      final recent = await repository.recentNames();
      final recentMs = timer.elapsedMilliseconds;
      timer.reset();
      final contacts = await repository.search('');
      final contactsListMs = timer.elapsedMilliseconds;
      expect(count, 4280);
      expect(recent, hasLength(3));
      expect(contacts, hasLength(4280));
      expect(recent.every((contact) => contact.phones.isEmpty && contact.tagNames.isEmpty), isTrue);
      // ignore: avoid_print
      print('PR8_HOME_PERF contacts=4280 count_ms=$countMs recent_ms=$recentMs contacts_list_ms=$contactsListMs hydrated_rows=0');
      // ignore: avoid_print
      print('PR8_TEST_PASS perf_home_and_list');
    } finally {
      await database.close();
    }
  });
}
