import 'dart:isolate';

import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/text/arabic_text_normalizer.dart';

enum RuleMatchField {
  displayName,
  organization,
  jobTitle,
  city,
  emailDomain,
  phoneSyntaxClass,
  phonePrefix,
  notes,
}

enum RuleMatchOperator { contains, startsWith, equals, honorificMatch }

enum MatchStrength {
  contains,
  startsWith,
  equals,
}

extension MatchStrengthOrder on MatchStrength {
  int get rank => switch (this) {
        MatchStrength.contains => 1,
        MatchStrength.startsWith => 2,
        MatchStrength.equals => 3,
      };

  String get arabicLabel => switch (this) {
        MatchStrength.contains => 'جزئي',
        MatchStrength.startsWith => 'بداية العبارة',
        MatchStrength.equals => 'مطابق تماماً',
      };
}

class ClassificationRuleDto {
  final String id;
  final String name;
  final String targetCategoryId;
  final String targetCategoryName;
  final String matchField;
  final String matchOperator;
  final String matchPattern;
  final String? appliesTo;
  final int priority;
  final bool isEnabled;

  const ClassificationRuleDto({
    required this.id,
    required this.name,
    required this.targetCategoryId,
    required this.targetCategoryName,
    required this.matchField,
    required this.matchOperator,
    required this.matchPattern,
    required this.appliesTo,
    required this.priority,
    required this.isEnabled,
  });
}

class ClassificationContactDto {
  final String id;
  final String entityType;
  final String displayName;
  final String organization;
  final String jobTitle;
  final String city;
  final String email;
  final String notes;
  final List<String> activePhoneRaw;
  final List<String> activePhoneNormalized;
  final List<String> assignedCategoryIds;
  final List<String> dismissedRuleIds;

  const ClassificationContactDto({
    required this.id,
    required this.entityType,
    required this.displayName,
    required this.organization,
    required this.jobTitle,
    required this.city,
    required this.email,
    required this.notes,
    required this.activePhoneRaw,
    required this.activePhoneNormalized,
    required this.assignedCategoryIds,
    required this.dismissedRuleIds,
  });
}

class ClassificationSuggestion {
  final String entityId;
  final String ruleId;
  final String ruleName;
  final String categoryId;
  final String categoryName;
  final MatchStrength matchStrength;

  const ClassificationSuggestion({
    required this.entityId,
    required this.ruleId,
    required this.ruleName,
    required this.categoryId,
    required this.categoryName,
    required this.matchStrength,
  });
}

class ClassificationScanResult {
  final List<ClassificationSuggestion> suggestions;
  final Map<String, int> groupedCategoryCounts;
  final int ruleEvaluations;
  final int eligibleContactsCount;
  final int enabledRulesCount;
  final int alreadyAssignedPairs;
  final int dismissedPairs;

  const ClassificationScanResult({
    required this.suggestions,
    required this.groupedCategoryCounts,
    required this.ruleEvaluations,
    required this.eligibleContactsCount,
    required this.enabledRulesCount,
    required this.alreadyAssignedPairs,
    required this.dismissedPairs,
  });

  bool get formulaIsExact => ruleEvaluations ==
      (eligibleContactsCount * enabledRulesCount) - alreadyAssignedPairs - dismissedPairs;
}

/// Main-isolate boundary: only immutable, plain Dart DTOs cross to the worker.
Future<ClassificationScanResult> evaluateRulesInIsolate({
  required List<ClassificationContactDto> contacts,
  required List<ClassificationRuleDto> rules,
  required int alreadyAssignedPairs,
  required int dismissedPairs,
}) {
  return Isolate.run(() => evaluateClassificationScan(
        contacts: contacts,
        rules: rules,
        alreadyAssignedPairs: alreadyAssignedPairs,
        dismissedPairs: dismissedPairs,
      ));
}

ClassificationScanResult evaluateClassificationScan({
  required List<ClassificationContactDto> contacts,
  required List<ClassificationRuleDto> rules,
  required int alreadyAssignedPairs,
  required int dismissedPairs,
}) {
  final evaluated = evaluateClassificationRules(contacts, rules);
  final unique = <String, ClassificationSuggestion>{};
  for (final suggestion in evaluated) {
    final key = '${suggestion.entityId}\u0000${suggestion.categoryId}';
    final existing = unique[key];
    if (existing == null || suggestion.matchStrength.rank > existing.matchStrength.rank) {
      unique[key] = suggestion;
    }
  }
  final suggestions = unique.values.toList(growable: false);
  final grouped = <String, int>{};
  for (final suggestion in suggestions) {
    grouped.update(suggestion.categoryName, (count) => count + 1, ifAbsent: () => 1);
  }
  return ClassificationScanResult(
    suggestions: suggestions,
    groupedCategoryCounts: grouped,
    ruleEvaluations: (contacts.length * rules.length) - alreadyAssignedPairs - dismissedPairs,
    eligibleContactsCount: contacts.length,
    enabledRulesCount: rules.length,
    alreadyAssignedPairs: alreadyAssignedPairs,
    dismissedPairs: dismissedPairs,
  );
}

List<ClassificationSuggestion> evaluateClassificationRules(
  List<ClassificationContactDto> contacts,
  List<ClassificationRuleDto> rules,
) {
  final suggestions = <ClassificationSuggestion>[];
  for (final contact in contacts) {
    for (final rule in rules) {
      if (rule.appliesTo != null && rule.appliesTo != contact.entityType) continue;
      if (contact.assignedCategoryIds.contains(rule.targetCategoryId) ||
          contact.dismissedRuleIds.contains(rule.id)) {
        continue;
      }
      final strength = _matches(contact, rule);
      if (strength != null) {
        suggestions.add(ClassificationSuggestion(
          entityId: contact.id,
          ruleId: rule.id,
          ruleName: rule.name,
          categoryId: rule.targetCategoryId,
          categoryName: rule.targetCategoryName,
          matchStrength: strength,
        ));
      }
    }
  }
  suggestions.sort((a, b) {
    final category = a.categoryName.compareTo(b.categoryName);
    if (category != 0) return category;
    final strength = b.matchStrength.rank.compareTo(a.matchStrength.rank);
    if (strength != 0) return strength;
    final rule = a.ruleName.compareTo(b.ruleName);
    return rule != 0 ? rule : a.entityId.compareTo(b.entityId);
  });
  return List<ClassificationSuggestion>.unmodifiable(suggestions);
}

MatchStrength? _matches(ClassificationContactDto contact, ClassificationRuleDto rule) {
  final pattern = ArabicTextNormalizer.normalizeForComparison(rule.matchPattern);
  if (pattern.isEmpty) return null;
  final field = switch (rule.matchField) {
    'display_name' => RuleMatchField.displayName,
    'organization' => RuleMatchField.organization,
    'job_title' => RuleMatchField.jobTitle,
    'city' => RuleMatchField.city,
    'email_domain' => RuleMatchField.emailDomain,
    'phone_syntax_class' => RuleMatchField.phoneSyntaxClass,
    'phone_prefix' => RuleMatchField.phonePrefix,
    'notes' => RuleMatchField.notes,
    _ => null,
  };
  final matchOperator = switch (rule.matchOperator) {
    'contains' => RuleMatchOperator.contains,
    'starts_with' => RuleMatchOperator.startsWith,
    'equals' => RuleMatchOperator.equals,
    'honorific_match' => RuleMatchOperator.honorificMatch,
    _ => null,
  };
  if (field == null || matchOperator == null) return null;
  final candidates = _fieldValues(contact, field);
  MatchStrength? best;
  for (final rawCandidate in candidates) {
    final candidate = ArabicTextNormalizer.normalizeForComparison(rawCandidate);
    final current = switch (matchOperator) {
      RuleMatchOperator.equals => candidate == pattern ? MatchStrength.equals : null,
      RuleMatchOperator.startsWith => candidate.startsWith(pattern) ? MatchStrength.startsWith : null,
      RuleMatchOperator.contains => candidate.contains(pattern) ? MatchStrength.contains : null,
      RuleMatchOperator.honorificMatch => _matchesLeadingHonorific(candidate, pattern)
          ? MatchStrength.equals
          : null,
    };
    if (current != null && (best == null || current.rank > best.rank)) best = current;
  }
  return best;
}

bool _matchesLeadingHonorific(String normalizedCandidate, String normalizedPattern) {
  final separator = normalizedCandidate.indexOf(' ');
  if (separator <= 0) return false;
  final firstToken = normalizedCandidate.substring(0, separator);
  final stripped = ArabicTextNormalizer.stripLeadingHonorifics(normalizedCandidate);
  return stripped != normalizedCandidate && firstToken == normalizedPattern;
}

List<String> _fieldValues(ClassificationContactDto contact, RuleMatchField field) {
  return switch (field) {
    RuleMatchField.displayName => <String>[contact.displayName],
    RuleMatchField.organization => <String>[contact.organization],
    RuleMatchField.jobTitle => <String>[contact.jobTitle],
    RuleMatchField.city => <String>[contact.city],
    RuleMatchField.emailDomain => <String>[_emailDomain(contact.email)],
    RuleMatchField.phoneSyntaxClass => contact.activePhoneRaw.map((raw) =>
        const PhoneIntelligenceEngine().classify(raw).syntaxClass.name).toList(growable: false),
    RuleMatchField.phonePrefix => contact.activePhoneNormalized.where((number) =>
        const PhoneIntelligenceEngine().classify(number).plausible).toList(growable: false),
    RuleMatchField.notes => <String>[contact.notes],
  };
}

String _emailDomain(String email) {
  final at = email.lastIndexOf('@');
  return at < 0 || at == email.length - 1 ? '' : email.substring(at + 1);
}
