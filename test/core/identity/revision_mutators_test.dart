import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
import 'package:tawasul_pro/features/triage/data/number_triage_repository.dart';
import 'package:tawasul_pro/features/triage/data/phone_sorting_repository.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('each entity and phone mutator bumps the owning revision once', () async {
    final database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: DatabaseSchema.create,
        onUpgrade: DatabaseSchema.upgrade,
      ),
    );
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      for (final id in <String>['plain', 'source', 'target']) {
        await database.insert('entities', <String, Object?>{
          'id': id,
          'entity_type': 'person',
          'display_name': 'Synthetic $id',
          'search_normalized': 'synthetic $id',
          'trust_level': 'unknown',
          'is_archived': 0,
          'notes': '',
          'created_at_utc': now,
          'updated_at_utc': now,
          'revision': 1,
        });
      }
      Future<void> addPhone(String id, String entityId, String raw, String normalized) async {
        await database.insert('entity_phones', <String, Object?>{
          'id': id,
          'entity_id': entityId,
          'label': 'mobile',
          'raw_number': raw,
          'normalized_e164': normalized,
          'phone_type': 'personal',
          'is_primary': 1,
          'is_active': 1,
          'status': 'active',
          'position': 0,
          'created_at_utc': now,
          'updated_at_utc': now,
        });
      }
      await addPhone('plain-phone', 'plain', '0770000001', '+967770000001');
      await addPhone('transfer-phone', 'source', '0770000002', '+967770000002');

      Future<int> revision(String id) async => (await database.query(
            'entities',
            columns: <String>['revision'],
            where: 'id = ?',
            whereArgs: <Object?>[id],
          )).single['revision'] as int;
      Future<void> expectBump(String label, String entityId, int before) async {
        final after = await revision(entityId);
        expect(after, before + 1, reason: '$label must increment $entityId exactly once');
        // ignore: avoid_print
        print('REVISION_BUMP mutator=$label entity=$entityId before=$before after=$after');
      }

      final identity = IdentityRepository(database);
      var before = await revision('plain');
      await identity.update(
        'plain',
        const EntityDraft(
          displayName: 'Synthetic plain updated',
          phones: <PhoneDraft>[
            PhoneDraft(
              rawNumber: '0770000001',
              phoneType: PhoneType.personal,
              isPrimary: true,
            ),
          ],
        ),
      );
      await expectBump('IdentityRepository.update', 'plain', before);

      before = await revision('plain');
      await identity.setTrustLevel('plain', level: TrustLevel.trusted);
      await expectBump('IdentityRepository.setTrustLevel', 'plain', before);

      before = await revision('plain');
      await identity.addAlias(
        'plain',
        aliasType: ContactAliasType.alternative,
        aliasValue: 'Synthetic alias',
      );
      await expectBump('IdentityRepository.addAlias', 'plain', before);
      final aliasId = (await database.query(
        'contact_aliases',
        columns: <String>['id'],
        where: "entity_id = 'plain'",
      )).single['id'] as String;
      before = await revision('plain');
      await identity.removeAlias(aliasId);
      await expectBump('IdentityRepository.removeAlias', 'plain', before);

      before = await revision('plain');
      await identity.setPhoneStatus(phoneId: 'plain-phone', status: PhoneStatus.inactive);
      await expectBump('IdentityRepository.setPhoneStatus', 'plain', before);
      before = await revision('plain');
      await identity.archive('plain');
      await expectBump('IdentityRepository.archive', 'plain', before);
      before = await revision('plain');
      await identity.restore('plain');
      await expectBump('IdentityRepository.restore', 'plain', before);

      before = await revision('source');
      final targetBeforeTransfer = await revision('target');
      await identity.transferPhone(
        phoneId: 'transfer-phone',
        toEntityId: 'target',
        reason: 'synthetic revision test',
      );
      await expectBump('IdentityRepository.transferPhone.source', 'source', before);
      await expectBump('IdentityRepository.transferPhone.target', 'target', targetBeforeTransfer);

      final sorting = PhoneSortingRepository(database);
      before = await revision('target');
      await sorting.correctNumber('transfer-phone', '0770000004');
      await expectBump('PhoneSortingRepository.correctNumber', 'target', before);
      before = await revision('target');
      await sorting.changeType('transfer-phone', 'work');
      await expectBump('PhoneSortingRepository.changeType', 'target', before);
      before = await revision('target');
      await sorting.archive('transfer-phone', note: 'synthetic archive');
      await expectBump('PhoneSortingRepository.archive', 'target', before);

      final classification = SqlcipherClassificationRepository(database);
      for (final (action, tag, fromTag) in <(ClassificationAction, String?, String?)>[
        (ClassificationAction.assign, 'Revision A', null),
        (ClassificationAction.move, 'Revision B', 'Revision A'),
        (ClassificationAction.clear, null, null),
      ]) {
        before = await revision('target');
        await classification.applyBatch(
          entityIds: const <String>['target'],
          action: action,
          tagName: tag,
          fromTagName: fromTag,
        );
        await expectBump('Classification.${action.name}', 'target', before);
      }

      await database.insert('number_triage_items', <String, Object?>{
        'id': 'revision-triage',
        'source_type': 'csv',
        'source_label': 'synthetic.csv',
        'source_candidate_id': 'revision-row',
        'display_name': 'Synthetic triage number',
        'raw_number': '0770000003',
        'normalized_e164': '+967770000003',
        'issue_type': 'incomplete_phone',
        'status': 'pending',
        'created_at_utc': now,
      });
      before = await revision('target');
      await SqlcipherNumberTriageRepository(database).linkToExisting(
        'revision-triage',
        'target',
      );
      await expectBump('NumberTriageRepository.linkToExisting', 'target', before);
    } finally {
      await database.close();
    }
  });
}
