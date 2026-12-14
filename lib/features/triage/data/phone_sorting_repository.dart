import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/identity_repository.dart';
import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/phone/phone_number_normalizer.dart';
import '../../../core/storage/search_index_sync.dart';
import '../domain/phone_sorting_models.dart';

class PhoneSortingRepository {
  final Database database;
  final String defaultCountryCode;
  final PhoneIntelligenceEngine engine;

  PhoneSortingRepository(
    this.database, {
    this.defaultCountryCode = '+967',
  }) : engine = PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode);

  Future<List<PhoneSortingRecord>> list({PhoneSortingFilter filter = PhoneSortingFilter.all}) async {
    final rows = (await database.rawQuery('''
SELECT p.*, e.display_name, e.trust_level
FROM entity_phones p
INNER JOIN entities e ON e.id = p.entity_id
WHERE e.merged_into_entity_id IS NULL
ORDER BY e.display_name COLLATE NOCASE ASC, p.position ASC, p.id ASC
''')).cast<Map<String, Object?>>();
    final activeEntityCounts = <String, Set<String>>{};
    final activeEntityOccurrences = <String, Map<String, int>>{};
    for (final row in rows) {
      final number = row['normalized_e164'] as String? ?? '';
      final entityId = row['entity_id'] as String? ?? '';
      if (number.isEmpty) {
        continue;
      }
      activeEntityCounts.putIfAbsent(number, () => <String>{}).add(entityId);
      final occurrences = activeEntityOccurrences.putIfAbsent(number, () => <String, int>{});
      occurrences[entityId] = (occurrences[entityId] ?? 0) + 1;
    }
    final records = <PhoneSortingRecord>[];
    for (final row in rows) {
      final id = row['id'] as String? ?? '';
      final entityId = row['entity_id'] as String? ?? '';
      final normalized = row['normalized_e164'] as String? ?? '';
      final isActive = (row['is_active'] as int? ?? 0) == 1;
      final flags = <PhoneRelationFlag>{};
      if ((activeEntityOccurrences[normalized]?[entityId] ?? 0) > 1) {
        flags.add(PhoneRelationFlag.duplicateSameEntity);
      }
      if ((activeEntityCounts[normalized]?.length ?? 0) > 1) {
        flags.add(PhoneRelationFlag.sharedAcrossEntities);
      }
      final status = row['status'] as String? ?? 'active';
      final trustLevel = row['trust_level'] as String? ?? '';
      final lifecycle = !isActive || status == 'archived'
          ? PhoneLifecycleStatus.archived
          : trustLevel == 'blocked'
              ? PhoneLifecycleStatus.blocked
              : PhoneLifecycleStatus.active;
      final intelligence = engine.classify(row['raw_number'] as String? ?? '');
      final needsReview = intelligence.syntaxClass == PhoneSyntaxClass.incomplete ||
          intelligence.syntaxClass == PhoneSyntaxClass.invalidUnverifiable ||
          intelligence.hints.isNotEmpty;
      records.add(PhoneSortingRecord(
        id: id,
        entityId: entityId,
        displayName: row['display_name'] as String? ?? '',
        rawNumber: row['raw_number'] as String? ?? '',
        normalizedNumber: normalized,
        phoneType: row['phone_type'] as String? ?? 'unknown',
        isActive: isActive,
        status: status,
        intelligence: intelligence,
        relations: Set<PhoneRelationFlag>.unmodifiable(flags),
        lifecycle: lifecycle == PhoneLifecycleStatus.active && needsReview
            ? PhoneLifecycleStatus.needsReview
            : lifecycle,
      ));
    }
    return records.where(filter.matches).toList(growable: false);
  }

  Future<Map<PhoneSortingFilter, int>> counts() async {
    final all = await list();
    final unlinked = (await database.rawQuery(
      "SELECT COUNT(*) AS count FROM number_triage_items WHERE status = 'pending' AND service_choice = '' "
      'AND (entity_id IS NULL OR entity_id IN '
      '(SELECT id FROM entities WHERE merged_into_entity_id IS NULL))',
    )).single['count'] as int? ?? 0;
    return <PhoneSortingFilter, int>{
      for (final filter in PhoneSortingFilter.values)
        filter: filter == PhoneSortingFilter.all
            ? all.length
            : filter == PhoneSortingFilter.unlinked
                ? unlinked
                : all.where(filter.matches).length,
    };
  }

  Future<void> correctNumber(
    String phoneId,
    String rawNumber, {
    bool ussdOverridden = false,
  }) async {
    final result = engine.classify(rawNumber, ussdOverridden: ussdOverridden);
    if (result.syntaxClass == PhoneSyntaxClass.invalidUnverifiable ||
        (result.syntaxClass == PhoneSyntaxClass.ussdServiceCode && !ussdOverridden)) {
      throw const FormatException('الرقم غير صالح للتصحيح؛ أكّد كود الخدمة صراحةً عند الحاجة.');
    }
    final normalized = result.syntaxClass == PhoneSyntaxClass.ussdServiceCode
        ? ''
        : normalizePhoneNumber(
            rawNumber,
            defaultCountryCode: defaultCountryCode,
          );
    final now = DateTime.now().toUtc().toIso8601String();
    await database.transaction<void>((transaction) async {
      final rows = await transaction.query(
        'entity_phones',
        columns: <String>['entity_id'],
        where: 'id = ?',
        whereArgs: <Object?>[phoneId],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('الرقم غير موجود.');
      }
      final entityId = rows.single['entity_id'] as String;
      await transaction.update('entity_phones', <String, Object?>{
        'raw_number': rawNumber,
        'normalized_e164': normalized,
        'updated_at_utc': now,
      }, where: 'id = ?', whereArgs: <Object?>[phoneId]);
      await _bumpRevision(transaction, entityId, now);
      await SearchIndexSynchronizer.refresh(transaction, <String>[entityId]);
    });
  }

  Future<void> changeType(String phoneId, String phoneType) async {
    const types = <String>{'personal', 'work', 'home', 'whatsapp', 'secondary', 'emergency', 'fax', 'unknown'};
    if (!types.contains(phoneType)) {
      throw ArgumentError.value(phoneType, 'phoneType');
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await database.transaction<void>((transaction) async {
      final rows = await transaction.query(
        'entity_phones', columns: <String>['entity_id'],
        where: 'id = ?', whereArgs: <Object?>[phoneId], limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('الرقم غير موجود.');
      }
      final entityId = rows.single['entity_id'] as String;
      await transaction.update('entity_phones', <String, Object?>{
        'phone_type': phoneType,
        'label': phoneType == 'personal' ? 'mobile' : phoneType,
        'updated_at_utc': now,
      }, where: 'id = ?', whereArgs: <Object?>[phoneId]);
      await _bumpRevision(transaction, entityId, now);
      await SearchIndexSynchronizer.refresh(transaction, <String>[entityId]);
    });
  }

  Future<void> archive(String phoneId, {String note = ''}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await database.transaction<void>((transaction) async {
      final rows = await transaction.query(
        'entity_phones', columns: <String>['entity_id'],
        where: 'id = ?', whereArgs: <Object?>[phoneId], limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('الرقم غير موجود.');
      }
      final entityId = rows.single['entity_id'] as String;
      await transaction.update('entity_phones', <String, Object?>{
        'is_active': 0,
        'status': 'archived',
        'updated_at_utc': now,
      }, where: 'id = ?', whereArgs: <Object?>[phoneId]);
      await transaction.rawUpdate(
        "UPDATE entity_phones SET notes = CASE WHEN notes = '' THEN ? ELSE notes || char(10) || ? END WHERE id = ?",
        <Object?>[note, note, phoneId],
      );
      await _bumpRevision(transaction, entityId, now);
      await SearchIndexSynchronizer.refresh(transaction, <String>[entityId]);
    });
  }

  Future<List<PhoneSortingEntity>> transferTargets(String excludingEntityId) async {
    final rows = (await database.query(
      'entities',
      columns: <String>['id', 'display_name'],
      where: 'id != ? AND is_archived = 0 AND merged_into_entity_id IS NULL',
      whereArgs: <Object?>[excludingEntityId],
      orderBy: 'display_name COLLATE NOCASE ASC',
      limit: 500,
    )).cast<Map<String, Object?>>();
    return rows.map((row) => PhoneSortingEntity(
      id: row['id'] as String? ?? '',
      displayName: row['display_name'] as String? ?? '',
    )).toList(growable: false);
  }

  Future<void> transfer({
    required String phoneId,
    required String toEntityId,
    required String reason,
  }) async {
    await IdentityRepository(database, defaultCountryCode: defaultCountryCode).transferPhone(
      phoneId: phoneId,
      toEntityId: toEntityId,
      reason: reason,
    );
  }

  Future<void> _bumpRevision(dynamic executor, String entityId, String now) async {
    await executor.rawUpdate(
      'UPDATE entities SET revision = revision + 1, updated_at_utc = ? WHERE id = ?',
      <Object?>[now, entityId],
    );
  }

}
