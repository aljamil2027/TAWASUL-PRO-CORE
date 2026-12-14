import 'package:sqflite_sqlcipher/sqflite.dart';

class DashboardDecisionCounts {
  final int duplicates;
  final int triage;
  final int uncategorized;
  final int noPhone;
  const DashboardDecisionCounts({required this.duplicates, required this.triage,
    required this.uncategorized, required this.noPhone});
}

/// Count persisted work only: this does not invoke duplicate analysis or hydrate contacts.
Future<DashboardDecisionCounts> readDashboardDecisionCounts(Database db) async {
  Future<int> count(String sql) async => (await db.rawQuery(sql)).single['n'] as int? ?? 0;
  final duplicates = await count('''SELECT COUNT(*) AS n FROM duplicate_candidates d
    WHERE d.status = 'pending'
      AND (d.entity_a_id IS NULL OR EXISTS (SELECT 1 FROM entities e WHERE e.id = d.entity_a_id AND e.merged_into_entity_id IS NULL))
      AND (d.entity_b_id IS NULL OR EXISTS (SELECT 1 FROM entities e WHERE e.id = d.entity_b_id AND e.merged_into_entity_id IS NULL))''');
  final triage = await count('''SELECT COUNT(*) AS n FROM number_triage_items t
    WHERE t.status = 'pending' AND t.service_choice = ''
      AND (t.entity_id IS NULL OR EXISTS (SELECT 1 FROM entities e WHERE e.id = t.entity_id AND e.merged_into_entity_id IS NULL))''');
  final uncategorized = await count('''SELECT COUNT(*) AS n FROM entities e
    WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM entity_tags et WHERE et.entity_id = e.id)''');
  final noPhone = await count('''SELECT COUNT(*) AS n FROM entities e
    WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM entity_phones p WHERE p.entity_id = e.id AND p.is_active = 1)''');
  return DashboardDecisionCounts(duplicates: duplicates, triage: triage, uncategorized: uncategorized, noPhone: noPhone);
}
