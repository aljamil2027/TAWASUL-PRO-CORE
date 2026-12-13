import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/duplicate_intelligence_engine.dart';
import '../../../core/identity/soft_merge_repository.dart';

import '../../../core/phone/phone_intelligence_engine.dart';

class DuplicateReviewSnapshot {
  final DuplicateIntelligenceResult analysis;
  final Map<String, DuplicateCandidateInput> entities;

  const DuplicateReviewSnapshot({required this.analysis, required this.entities});
}

class DuplicateIntelligenceRepository {
  final Database database;
  final DuplicateIntelligenceEngine engine;
  final SoftMergeRepository mergeRepository;

  DuplicateIntelligenceRepository(this.database)
      : engine = DuplicateIntelligenceEngine(),
        mergeRepository = SoftMergeRepository(database);

  Future<DuplicateReviewSnapshot> analyze() async {
    final entityRows = (await database.rawQuery('''
SELECT e.id, e.display_name, e.trust_level,
       COALESCE(p.email, '') AS email,
       COALESCE(p.organization_name, '') AS organization,
       COALESCE(p.city, '') AS city
FROM entities e
LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY e.id ASC
''')).cast<Map<String, Object?>>();
    final phonesById = <String, List<String>>{};
    final phoneRows = (await database.rawQuery('''
SELECT p.entity_id, p.raw_number, p.normalized_e164
FROM entity_phones p
INNER JOIN entities e ON e.id = p.entity_id
WHERE p.is_active = 1 AND e.merged_into_entity_id IS NULL AND e.is_archived = 0
''')).cast<Map<String, Object?>>();
    for (final phone in phoneRows) {
      final id = phone['entity_id'] as String?;
      final number = phone['normalized_e164'] as String? ?? '';
      if (id != null && number.isNotEmpty &&
          const PhoneIntelligenceEngine().classify(phone['raw_number'] as String).plausible) {
        phonesById.putIfAbsent(id, () => <String>[]).add(number);
      }
    }
    final inputs = entityRows.map((row) {
      final id = row['id'] as String? ?? '';
      final phones = List<String>.unmodifiable(phonesById[id] ?? const <String>[]);
      return DuplicateCandidateInput(
        id: id,
        displayName: row['display_name'] as String? ?? '',
        normalizedPhones: phones,
        email: row['email'] as String? ?? '',
        organization: row['organization'] as String? ?? '',
        city: row['city'] as String? ?? '',
        needsFollowUp: row['trust_level'] == 'needs_follow_up' || phones.isEmpty,
      );
    }).toList(growable: false);
    final result = await engine.analyze(inputs);
    return DuplicateReviewSnapshot(
      analysis: result,
      entities: <String, DuplicateCandidateInput>{for (final input in inputs) input.id: input},
    );
  }

  Future<String> merge({required String survivorId, required String absorbedId}) =>
      mergeRepository.merge(survivorId: survivorId, absorbedId: absorbedId);

  Future<List<Map<String, Object?>>> activeMerges() async =>
      (await database.query(
        'contact_merge_history',
        where: 'undone_at_utc IS NULL',
        orderBy: 'merged_at_utc DESC',
        limit: 100,
      )).cast<Map<String, Object?>>();

  Future<void> undo(String mergeId) async {
    await mergeRepository.undoMerge(mergeId);
  }

  Future<void> restoreAbsorbedOnly(String mergeId) =>
      mergeRepository.restoreAbsorbedOnly(mergeId);
}
