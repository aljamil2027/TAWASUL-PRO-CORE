import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

void main() {
  test('hybrid schema is versioned and defines the PIOS identity tables', () {
    expect(DatabaseSchema.version, 4);
    expect(DatabaseSchema.hybridSchemaVersion, 2);
    expect(DatabaseSchema.importSchemaVersion, 3);
    expect(DatabaseSchema.createImportJobsSql, contains('device_contacts'));
    expect(DatabaseSchema.createImportJobItemsSql, contains('snapshot_before_json'));
    expect(DatabaseSchema.createDuplicateCandidatesSql, contains('confidence_score'));
    expect(DatabaseSchema.createImportJobsSql, contains('overwritten_count'));
    expect(DatabaseSchema.createImportJobsSql, contains('flagged_count'));
    expect(DatabaseSchema.createNumberTriageItemsSql, contains('issue_type'));
    expect(DatabaseSchema.createNumberTriageItemsIndexSql, contains('idx_number_triage_items_queue'));
    expect(DatabaseSchema.createEntitiesSql, contains('search_normalized'));
    expect(DatabaseSchema.createEntitiesSql, contains('updated_at_utc'));
    expect(DatabaseSchema.createEntitiesSql, contains('revision'));
    expect(DatabaseSchema.createEntitiesSql, contains('sync_status'));
    expect(DatabaseSchema.createPersonProfilesSql, contains('FOREIGN KEY'));
    expect(DatabaseSchema.createEntityPhonesSql, contains('normalized_e164'));
    expect(DatabaseSchema.createPhoneOwnershipHistorySql, contains('ownership_transfer'));
    expect(DatabaseSchema.createPhoneOwnershipHistorySql, contains('recorded_at_utc'));
    expect(DatabaseSchema.createTimelineEventsSql, contains('occurred_at_utc'));
    expect(DatabaseSchema.createTimelineEventsSql, contains('recorded_at_utc'));
  });

  test('legacy v1 definitions retain category and cascading phone records', () {
    expect(DatabaseSchema.createContactsSql, contains('category'));
    expect(DatabaseSchema.createContactPhonesSql, contains('contact_id'));
    expect(DatabaseSchema.createContactPhonesSql, contains('ON DELETE CASCADE'));
  });
}
