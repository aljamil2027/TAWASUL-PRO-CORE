import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

/// Sprint 1 proof (B): unlimited multi-phone rows with rich metadata, and a
/// per-number `phone_identity_history` chain that keeps every ownership
/// transition (2020 → 2023 → 2024) instead of overwriting it. Archiving a
/// number must never delete it.
void main() {
  sqfliteFfiInit();

  late Database database;
  late IdentityRepository repository;

  setUp(() async {
    database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: DatabaseSchema.create,
        onUpgrade: DatabaseSchema.upgrade,
      ),
    );
    repository = IdentityRepository(database, defaultCountryCode: '+967');
  });

  tearDown(() => database.close());

  test('invalid work number remains stored without becoming an owner key', () async {
    const invalid = '+967123456789';
    final id = await repository.create(const EntityDraft(
      displayName: 'اختبار', phones: [PhoneDraft(rawNumber: invalid, phoneType: PhoneType.work)],
    ));
    final rows = await database.query('entity_phones', where: 'entity_id = ?', whereArgs: [id]);
    expect(rows.single['raw_number'], invalid);
    expect(rows.single['normalized_e164'], invalid);
    expect(await repository.findPhoneOwner(invalid), isNull);
  });

  test(
    'multi-phone contacts keep every number through transfers, and the '
    '2020→2023→2024 ownership chain stays append-only',
    () async {
      final ahmedId = await repository.create(
        const EntityDraft(
          displayName: 'أحمد',
          phones: <PhoneDraft>[
            PhoneDraft(
              rawNumber: '+967777111222',
              phoneType: PhoneType.personal,
              isPrimary: true,
            ),
            PhoneDraft(
              rawNumber: '+967731456789',
              phoneType: PhoneType.work,
            ),
          ],
        ),
      );
      final aliId = await repository.create(
        const EntityDraft(
          displayName: 'علي',
          phones: <PhoneDraft>[
            PhoneDraft(rawNumber: '+967999888777', phoneType: PhoneType.personal),
          ],
        ),
      );
      final saraId = await repository.create(
        const EntityDraft(displayName: 'سارة'),
      );

      // Both numbers of the multi-phone contact are stored and resolvable.
      final firstOwner = await repository.findPhoneOwner('+967777111222');
      final secondOwner = await repository.findPhoneOwner('+967731456789');
      expect(firstOwner?.entityId, ahmedId);
      expect(secondOwner?.entityId, ahmedId);
      expect(firstOwner?.isPrimary, isTrue);
      expect(secondOwner?.phoneType, PhoneType.work);

      // ------------------------------------------------------------- //
      // A multi-year ownership chain on one number: three explicit
      // transitions, newest first, none overwriting another.
      // ------------------------------------------------------------- //
      const chainNumber = '+967555000111';
      await repository.recordPhoneIdentityChange(
        normalizedNumber: chainNumber,
        previousOwnerName: 'سالم',
        currentEntityId: ahmedId,
        currentOwnerName: 'أحمد',
        changedAt: '2020-03-01T09:00:00.000Z',
        reason: 'شراء الرقم',
        source: 'import',
        notes: 'سجل تاريخي',
      );
      await repository.recordPhoneIdentityChange(
        normalizedNumber: chainNumber,
        previousOwnerName: 'أحمد',
        currentEntityId: aliId,
        currentOwnerName: 'علي',
        changedAt: '2023-06-15T09:00:00.000Z',
        reason: 'بيع الرقم',
      );
      await repository.recordPhoneIdentityChange(
        normalizedNumber: chainNumber,
        previousOwnerName: 'علي',
        currentEntityId: saraId,
        currentOwnerName: 'سارة',
        changedAt: '2024-09-01T09:00:00.000Z',
        reason: 'إعادة البيع',
      );

      final chain = await repository.phoneIdentityHistoryForNumber(chainNumber);
      expect(chain, hasLength(3), reason: 'no transition may overwrite another');
      expect(chain[0].changedAt, '2024-09-01T09:00:00.000Z');
      expect(chain[0].previousOwnerName, 'علي');
      expect(chain[0].currentOwnerName, 'سارة');
      expect(chain[1].changedAt, '2023-06-15T09:00:00.000Z');
      expect(chain[1].previousOwnerName, 'أحمد');
      expect(chain[1].currentOwnerName, 'علي');
      expect(chain[2].changedAt, '2020-03-01T09:00:00.000Z');
      expect(chain[2].previousOwnerName, 'سالم');
      expect(chain[2].currentOwnerName, 'أحمد');
      expect(chain[2].reason, 'شراء الرقم');
      expect(chain[2].notes, 'سجل تاريخي');
      expect(chain[2].source, 'import');

      // ------------------------------------------------------------- //
      // Ownership transfer A → B → C: the row moves, history accumulates,
      // and the contact's other phone is untouched.
      // ------------------------------------------------------------- //
      final phoneCountBefore =
          (await database.query('entity_phones')).length;
      expect(phoneCountBefore, 3);

      final movable = await repository.findPhoneOwner('+967777111222');
      expect(movable, isNotNull);
      await repository.transferPhone(
        phoneId: movable!.id,
        toEntityId: aliId,
        reason: 'بيع الرقم لعلي',
      );

      final afterFirstTransfer = await repository.findPhoneOwner('+967777111222');
      expect(afterFirstTransfer?.entityId, aliId);
      // Ahmed keeps his second number: transfers move rows, never drop them.
      final ahmedPhones = await database.query(
        'entity_phones',
        where: 'entity_id = ? AND is_active = 1',
        whereArgs: <Object?>[ahmedId],
      );
      expect(ahmedPhones, hasLength(1));
      expect(ahmedPhones.single['normalized_e164'], '+967731456789');

      // Ali's chain: the transfer just made (newest) plus his 2023 step of
      // the explicit chain above — both rows survive side by side.
      final aliPhones = await repository.phoneIdentityHistoryFor(aliId);
      expect(aliPhones, hasLength(2));
      final aliTransfer = aliPhones.first;
      expect(aliTransfer.previousEntityId, ahmedId);
      expect(aliTransfer.previousOwnerName, 'أحمد');
      expect(aliTransfer.currentOwnerName, 'علي');
      expect(aliTransfer.reason, 'بيع الرقم لعلي');
      expect(aliPhones.last.changedAt, '2023-06-15T09:00:00.000Z');

      final ownershipRows = await database.query(
        'phone_ownership_history',
        where: "change_type = 'ownership_transfer'",
      );
      expect(ownershipRows, hasLength(1));
      expect(ownershipRows.single['previous_display_name'], 'أحمد');
      expect(ownershipRows.single['new_display_name'], 'علي');
      expect(ownershipRows.single['reason'], 'بيع الرقم لعلي');

      await repository.transferPhone(
        phoneId: afterFirstTransfer!.id,
        toEntityId: saraId,
        reason: 'بيع الرقم لسارة',
      );
      final afterSecondTransfer = await repository.findPhoneOwner('+967777111222');
      expect(afterSecondTransfer?.entityId, saraId);

      final fullChain = await repository.phoneIdentityHistoryForNumber(
        '+967777111222',
      );
      expect(fullChain, hasLength(2), reason: 'both transfers are mirrored');
      expect(fullChain[0].currentEntityId, saraId);
      expect(fullChain[0].previousEntityId, aliId);
      expect(fullChain[1].currentEntityId, aliId);
      expect(fullChain[1].previousEntityId, ahmedId);

      // Row-count invariant: two transfers moved one row; nothing vanished.
      final phoneCountAfter =
          (await database.query('entity_phones')).length;
      expect(phoneCountAfter, phoneCountBefore);
    },
  );

  test('archiving a number disables it without ever deleting the row', () async {
    final entityId = await repository.create(
      const EntityDraft(
        displayName: 'مريم',
        phones: <PhoneDraft>[
          PhoneDraft(rawNumber: '+967700111222', isPrimary: true),
          PhoneDraft(rawNumber: '+967700333444'),
        ],
      ),
    );
    final target = await repository.findPhoneOwner('+967700333444');
    expect(target, isNotNull);
    final rowsBefore = (await database.query('entity_phones')).length;

    await repository.setPhoneStatus(
      phoneId: target!.id,
      status: PhoneStatus.archived,
    );

    final archivedRow = (await database.query(
      'entity_phones',
      where: 'id = ?',
      whereArgs: <Object?>[target.id],
    ))
        .single;
    expect(archivedRow['status'], 'archived');
    expect(archivedRow['is_active'], 0);
    expect(archivedRow['deleted_at_utc'], isNull);
    expect((await database.query('entity_phones')).length, rowsBefore);
    expect(await repository.findPhoneOwner('+967700333444'), isNull,
        reason: 'an archived number no longer claims ownership');
    // The contact still lists it as an archived entry.
    final record = await repository.findById(entityId);
    expect(record!.phones, hasLength(2));
    expect(
      record.phones.firstWhere((phone) => phone.id == target.id).status,
      PhoneStatus.archived,
    );

    await repository.setPhoneStatus(
      phoneId: target.id,
      status: PhoneStatus.active,
    );
    final restored = await repository.findPhoneOwner('+967700333444');
    expect(restored?.entityId, entityId);
    expect((await database.query('entity_phones')).length, rowsBefore,
        reason: 'restore reuses the same row');
  });
}
