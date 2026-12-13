import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/uuid_value.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../domain/classification_models.dart';
import '../domain/classification_rule_engine.dart';
import 'classification_repository.dart';

class ClassificationRulesRepository {
  final Database database;
  final ClassificationRepository categories;

  const ClassificationRulesRepository({required this.database, required this.categories});

  Future<List<ClassificationRuleDto>> listRules({bool enabledOnly = false}) async {
    final rows = await database.rawQuery('''
SELECT r.*, t.name AS category_name
FROM classification_rules r
LEFT JOIN tags t ON t.id = r.target_category_id
${enabledOnly ? 'WHERE r.is_enabled = 1 AND t.id IS NOT NULL' : ''}
ORDER BY r.priority DESC, r.name COLLATE NOCASE
''');
    return rows.map((row) => ClassificationRuleDto(
      id: row['id'] as String? ?? '',
      name: row['name'] as String? ?? '',
      targetCategoryId: row['target_category_id'] as String? ?? '',
      targetCategoryName: row['category_name'] as String? ?? '',
      matchField: row['match_field'] as String? ?? 'display_name',
      matchOperator: row['match_operator'] as String? ?? 'contains',
      matchPattern: row['match_pattern'] as String? ?? '',
      appliesTo: row['applies_to'] as String?,
      priority: row['priority'] as int? ?? 0,
      isEnabled: (row['is_enabled'] as int? ?? 0) == 1,
    )).toList(growable: false);
  }

  Future<String> createRule({
    required String name,
    required String targetCategoryId,
    required String matchField,
    required String matchOperator,
    required String matchPattern,
    String? appliesTo,
    int priority = 0,
  }) async {
    _validateRule(matchField, matchOperator, appliesTo, matchPattern);
    final id = UuidValue.v4();
    final now = DateTime.now().toUtc().toIso8601String();
    await database.insert('classification_rules', <String, Object?>{
      'id': id,
      'name': name.trim(),
      'target_category_id': targetCategoryId,
      'is_enabled': 1,
      'is_system_default': 0,
      'priority': priority,
      'applies_to': appliesTo,
      'match_field': matchField,
      'match_operator': matchOperator,
      'match_pattern': matchPattern.trim(),
      'created_at_utc': now,
      'updated_at_utc': now,
    });
    return id;
  }

  Future<void> updateRule({
    required String id,
    required String name,
    required String targetCategoryId,
    required String matchField,
    required String matchOperator,
    required String matchPattern,
    String? appliesTo,
    int priority = 0,
  }) async {
    _validateRule(matchField, matchOperator, appliesTo, matchPattern);
    await database.update('classification_rules', <String, Object?>{
      'name': name.trim(),
      'target_category_id': targetCategoryId,
      'priority': priority,
      'applies_to': appliesTo,
      'match_field': matchField,
      'match_operator': matchOperator,
      'match_pattern': matchPattern.trim(),
      'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
    }, where: 'id = ?', whereArgs: <Object?>[id]);
  }

  Future<void> setEnabled(String ruleId, bool enabled) async {
    await database.update('classification_rules', <String, Object?>{
      'is_enabled': enabled ? 1 : 0,
      'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
    }, where: 'id = ?', whereArgs: <Object?>[ruleId]);
  }

  Future<void> deleteRule(String ruleId) => database.delete(
        'classification_rules',
        where: 'id = ?',
        whereArgs: <Object?>[ruleId],
      );

  Future<ClassificationScanResult> scan() async {
    final rules = await listRules(enabledOnly: true);
    final entities = await database.rawQuery('''
SELECT e.id, e.entity_type, e.display_name, e.notes,
       COALESCE(p.organization_name, '') AS organization_name,
       COALESCE(p.job_title, '') AS job_title,
       COALESCE(p.city, '') AS city,
       COALESCE(p.email, '') AS email
FROM entities e
LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY e.id
''');
    final contactsById = <String, _ContactBuilder>{
      for (final row in entities)
        row['id'] as String: _ContactBuilder(
          id: row['id'] as String,
          entityType: row['entity_type'] as String? ?? 'person',
          displayName: row['display_name'] as String? ?? '',
          organization: row['organization_name'] as String? ?? '',
          jobTitle: row['job_title'] as String? ?? '',
          city: row['city'] as String? ?? '',
          email: row['email'] as String? ?? '',
          notes: row['notes'] as String? ?? '',
        ),
    };

    final assignmentRows = await database.rawQuery('''
SELECT et.entity_id, et.tag_id FROM entity_tags et
INNER JOIN entities e ON e.id = et.entity_id
WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
''');
    for (final row in assignmentRows) {
      contactsById[row['entity_id'] as String]?.assignedCategoryIds.add(row['tag_id'] as String);
    }
    final dismissalRows = await database.rawQuery('''
SELECT d.entity_id, d.rule_id FROM classification_suggestion_dismissals d
INNER JOIN entities e ON e.id = d.entity_id
WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
''');
    for (final row in dismissalRows) {
      contactsById[row['entity_id'] as String]?.dismissedRuleIds.add(row['rule_id'] as String);
    }
    final phoneRows = await database.rawQuery('''
SELECT ep.entity_id, ep.raw_number, ep.normalized_e164
FROM entity_phones ep INNER JOIN entities e ON e.id = ep.entity_id
WHERE ep.is_active = 1 AND e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY ep.entity_id, ep.position
''');
    for (final row in phoneRows) {
      final contact = contactsById[row['entity_id'] as String];
      if (contact == null) continue;
      contact.activePhoneRaw.add(row['raw_number'] as String? ?? '');
      contact.activePhoneNormalized.add(row['normalized_e164'] as String? ?? '');
    }

    final contacts = contactsById.values.map((contact) => contact.toDto()).toList(growable: false);
    var alreadyAssigned = 0;
    var dismissed = 0;
    for (final contact in contacts) {
      for (final rule in rules) {
        if (contact.assignedCategoryIds.contains(rule.targetCategoryId)) {
          alreadyAssigned++;
        } else if (contact.dismissedRuleIds.contains(rule.id)) {
          dismissed++;
        }
      }
    }

    return evaluateRulesInIsolate(
      contacts: contacts,
      rules: rules,
      alreadyAssignedPairs: alreadyAssigned,
      dismissedPairs: dismissed,
    );
  }

  Future<void> dismiss(ClassificationSuggestion suggestion) async {
    await database.insert('classification_suggestion_dismissals', <String, Object?>{
      'id': UuidValue.v4(),
      'entity_id': suggestion.entityId,
      'rule_id': suggestion.ruleId,
      'target_category_id': suggestion.categoryId,
      'dismissed_at_utc': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<int> acceptOne(ClassificationSuggestion suggestion, {String? editedCategoryId}) async {
    final category = await _resolveCategory(editedCategoryId ?? suggestion.categoryId);
    return categories.applyBatch(
      entityIds: <String>[suggestion.entityId],
      action: ClassificationAction.assign,
      tagName: category.name,
      source: 'rule_suggestion',
    ).then((result) => result.affectedCount);
  }

  /// This method is invoked only from an explicit user confirmation control.
  Future<int> acceptCategory(
    Iterable<ClassificationSuggestion> suggestions, {
    required String categoryId,
  }) async {
    final category = await _resolveCategory(categoryId);
    final entityIds = suggestions
        .where((suggestion) => suggestion.categoryId == categoryId)
        .map((suggestion) => suggestion.entityId)
        .toSet()
        .toList(growable: false);
    if (entityIds.isEmpty) return 0;
    return (await categories.applyBatch(
      entityIds: entityIds,
      action: ClassificationAction.assign,
      tagName: category.name,
      source: 'rule_suggestion',
    )).affectedCount;
  }

  Future<int> acceptAll(Iterable<ClassificationSuggestion> suggestions) async {
    final grouped = <String, List<ClassificationSuggestion>>{};
    for (final suggestion in suggestions) {
      grouped.putIfAbsent(suggestion.categoryId, () => <ClassificationSuggestion>[]).add(suggestion);
    }
    var accepted = 0;
    for (final entry in grouped.entries) {
      accepted += await acceptCategory(entry.value, categoryId: entry.key);
    }
    return accepted;
  }

  Future<void> resetDismissals({String? ruleId}) async {
    if (ruleId == null) {
      await database.delete('classification_suggestion_dismissals');
    } else {
      await database.delete('classification_suggestion_dismissals',
          where: 'rule_id = ?', whereArgs: <Object?>[ruleId]);
    }
  }

  Future<TagRecordRef> _resolveCategory(String id) async {
    final rows = await database.query('tags',
        columns: <String>['id', 'name'], where: 'id = ?', whereArgs: <Object?>[id], limit: 1);
    if (rows.isEmpty) throw StateError('The suggested category no longer exists.');
    return TagRecordRef(id, rows.single['name'] as String? ?? '');
  }

  void _validateRule(String field, String matchOperator, String? appliesTo, String pattern) {
    const fields = <String>{
      'display_name', 'organization', 'job_title', 'city', 'email_domain',
      'phone_syntax_class', 'phone_prefix', 'notes',
    };
    const operators = <String>{'contains', 'starts_with', 'equals', 'honorific_match'};
    if (!fields.contains(field) || !operators.contains(matchOperator) ||
        appliesTo != null && !const <String>{'person', 'organization', 'place', 'project', 'other'}.contains(appliesTo) ||
        ArabicTextNormalizer.normalizeForComparison(pattern).isEmpty) {
      throw ArgumentError('Invalid deterministic classification rule.');
    }
  }
}

class _ContactBuilder {
  final String id;
  final String entityType;
  final String displayName;
  final String organization;
  final String jobTitle;
  final String city;
  final String email;
  final String notes;
  final List<String> activePhoneRaw = <String>[];
  final List<String> activePhoneNormalized = <String>[];
  final Set<String> assignedCategoryIds = <String>{};
  final Set<String> dismissedRuleIds = <String>{};

  _ContactBuilder({
    required this.id,
    required this.entityType,
    required this.displayName,
    required this.organization,
    required this.jobTitle,
    required this.city,
    required this.email,
    required this.notes,
  });

  ClassificationContactDto toDto() => ClassificationContactDto(
        id: id,
        entityType: entityType,
        displayName: displayName,
        organization: organization,
        jobTitle: jobTitle,
        city: city,
        email: email,
        notes: notes,
        activePhoneRaw: List<String>.unmodifiable(activePhoneRaw),
        activePhoneNormalized: List<String>.unmodifiable(activePhoneNormalized),
        assignedCategoryIds: assignedCategoryIds.toList(growable: false),
        dismissedRuleIds: dismissedRuleIds.toList(growable: false),
      );
}

class TagRecordRef {
  final String id;
  final String name;

  const TagRecordRef(this.id, this.name);
}
