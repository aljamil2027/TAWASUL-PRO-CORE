import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';

/// Sprint 1 proof (C): all eight trust states, reason-gated risk transitions,
/// and an append-only `contact_trust_history` audit trail that the database
/// itself refuses to mutate.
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

  test('the legacy six-state values map onto the eight-state scale', () {
    expect(migrateLegacyTrustLevelValue('normal'), 'unknown');
    expect(migrateLegacyTrustLevelValue('needs_review'), 'needs_follow_up');
    expect(migrateLegacyTrustLevelValue('fraud'), 'potential_fraud');
    expect(migrateLegacyTrustLevelValue('trusted'), 'trusted');
    expect(migrateLegacyTrustLevelValue('suspicious'), 'suspicious');
    expect(migrateLegacyTrustLevelValue('blocked'), 'blocked');
    expect(migrateLegacyTrustLevelValue('very_trusted'), 'very_trusted');
    expect(migrateLegacyTrustLevelValue('spam'), 'spam');
    expect(migrateLegacyTrustLevelValue('unknown'), 'unknown');
    expect(migrateLegacyTrustLevelValue(null), 'unknown');
    expect(migrateLegacyTrustLevelValue('something_else'), 'unknown');

    expect(
      riskInducingTrustLevels,
      unorderedEquals(<TrustLevel>[
        TrustLevel.suspicious,
        TrustLevel.spam,
        TrustLevel.blocked,
        TrustLevel.potentialFraud,
      ]),
    );
    for (final level in TrustLevel.values) {
      expect(
        trustLevelRequiresReason(level),
        riskInducingTrustLevels.contains(level),
        reason: 'only risk levels demand a reason',
      );
    }
    expect(TrustLevel.values, hasLength(8));
  });

  test(
    'every one of the eight states is reachable, reason-gated, and audited',
    () async {
      final entityId = await repository.create(
        const EntityDraft(displayName: 'خالد'),
      );

      // Risk states refuse to save without a reason, and the refusal must
      // not leave a half-written audit row behind.
      await expectLater(
        repository.setTrustLevel(entityId, level: TrustLevel.suspicious),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        repository.setTrustLevel(entityId, level: TrustLevel.spam),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        repository.setTrustLevel(entityId, level: TrustLevel.blocked),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        repository.setTrustLevel(entityId, level: TrustLevel.potentialFraud),
        throwsA(isA<ArgumentError>()),
      );
      expect(await repository.trustHistoryFor(entityId), isEmpty,
          reason: 'rejected transitions write nothing');

      // Walk through all eight states; each accepted change appends exactly
      // one audit row with its own old/new pair.
      const route = <(TrustLevel, String)>[
        (TrustLevel.veryTrusted, ''),
        (TrustLevel.trusted, ''),
        (TrustLevel.needsFollowUp, ''),
        (TrustLevel.suspicious, 'سلوك مريب'),
        (TrustLevel.spam, 'رسائل متكررة'),
        (TrustLevel.blocked, 'رقم محظور بطلب المستخدم'),
        (TrustLevel.potentialFraud, 'احتيال مؤكد'),
        (TrustLevel.unknown, ''),
      ];
      var previous = TrustLevel.unknown;
      for (final (level, reason) in route) {
        await repository.setTrustLevel(
          entityId,
          level: level,
          reason: reason,
          note: 'ملاحظة ${trustLevelValue(level)}',
        );
        previous = level;
      }
      expect(previous, TrustLevel.unknown);

      final record = await repository.findById(entityId);
      expect(record!.trustLevel, TrustLevel.unknown,
          reason: 'the entity ends on the last state of the route');

      final history = await repository.trustHistoryFor(entityId);
      expect(history, hasLength(route.length));
      // Newest first: the last transition is on top.
      expect(history.first.newLevel, TrustLevel.unknown);
      expect(history.first.oldLevel, TrustLevel.potentialFraud);
      expect(history.first.changedBy, 'user');
      expect(history.first.reason, '');
      expect(history.last.newLevel, TrustLevel.veryTrusted);
      expect(history.last.oldLevel, TrustLevel.unknown);
      for (final row in history) {
        expect(row.changedAt, isNotEmpty);
        expect(row.newLevel, isNotNull);
      }
      // The full old→new chain reads backwards through the route.
      final forward = history.reversed.toList(growable: false);
      for (var index = 0; index < route.length; index++) {
        expect(forward[index].newLevel, route[index].$1);
        expect(forward[index].oldLevel,
            index == 0 ? TrustLevel.unknown : route[index - 1].$1);
        expect(forward[index].reason, route[index].$2);
      }

      // A no-op transition appends nothing.
      await repository.setTrustLevel(entityId, level: TrustLevel.unknown);
      expect(await repository.trustHistoryFor(entityId), hasLength(route.length));

      // Every accepted change is mirrored into the timeline.
      final events = await database.query(
        'timeline_events',
        where: "entity_id = ? AND event_type = 'trust_changed'",
        whereArgs: <Object?>[entityId],
      );
      expect(events, hasLength(route.length));

      // ------------------------------------------------------------- //
      // The audit table is append-only at the database level: UPDATE and
      // DELETE must both be rejected by the schema triggers.
      // ------------------------------------------------------------- //
      await expectLater(
        database.rawUpdate(
          'UPDATE contact_trust_history SET new_level = ? WHERE entity_id = ?',
          <Object?>['blocked', entityId],
        ),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        database.rawDelete(
          'DELETE FROM contact_trust_history WHERE entity_id = ?',
          <Object?>[entityId],
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await repository.trustHistoryFor(entityId), hasLength(route.length));

      // An edit-form trust change is audited too, with its own reason.
      await repository.update(
        entityId,
        const EntityDraft(displayName: 'خالد', trustLevel: TrustLevel.spam),
        reason: 'من نموذج التحرير',
      );
      final afterEdit = await repository.trustHistoryFor(entityId);
      expect(afterEdit, hasLength(route.length + 1));
      expect(afterEdit.first.oldLevel, TrustLevel.unknown);
      expect(afterEdit.first.newLevel, TrustLevel.spam);
      expect(afterEdit.first.changedBy, 'app');
      expect(afterEdit.first.reason, 'من نموذج التحرير');
      expect(afterEdit.first.note, isNotNull);
    },
  );

  test('the entities CHECK constraint accepts exactly the eight states', () async {
    for (final level in TrustLevel.values) {
      await database.insert('entities', <String, Object?>{
        'id': 'check-${trustLevelValue(level)}',
        'entity_type': 'person',
        'display_name': 'مستوى ${trustLevelValue(level)}',
        'search_normalized': 'مستوى ${trustLevelValue(level)}',
        'trust_level': trustLevelValue(level),
        'is_archived': 0,
        'notes': '',
        'created_at_utc': '2026-12-11T00:00:00.000Z',
        'updated_at_utc': '2026-12-11T00:00:00.000Z',
        'revision': 1,
      });
    }
    await expectLater(
      database.insert('entities', <String, Object?>{
        'id': 'check-invalid',
        'entity_type': 'person',
        'display_name': 'خاطئ',
        'search_normalized': 'خاطئ',
        'trust_level': 'normal',
        'is_archived': 0,
        'notes': '',
        'created_at_utc': '2026-12-11T00:00:00.000Z',
        'updated_at_utc': '2026-12-11T00:00:00.000Z',
        'revision': 1,
      }),
      throwsA(isA<DatabaseException>()),
      reason: 'the legacy six-state value no longer exists',
    );
  });
}
