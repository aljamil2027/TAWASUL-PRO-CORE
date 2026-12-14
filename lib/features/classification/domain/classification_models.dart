import '../../../core/phone/phone_intelligence_engine.dart';

/// Filters available in the bulk classification workspace. The values are
/// local UI state; the repository translates them into bounded SQL.
enum WorkshopScope { all, uncategorized, importBatch, operatorPrefix, ftsSearch, category, trustTier }

enum ClassificationAction { assign, remove, move, clear }

/// The first six E.164 characters (`+96777`, for example) identify the
/// country code plus the leading operator/prefix digits without guessing an
/// operator name that may change with number portability.
String operatorPrefixOf(String normalizedE164) {
  final value = normalizedE164.trim();
  if (!const PhoneIntelligenceEngine().classify(value).plausible) {
    return '';
  }
  return value.length <= 6 ? value : value.substring(0, 6);
}

class WorkshopFilter {
  final WorkshopScope scope;
  final String query;
  final String batchId;
  final String prefix;
  final String categoryId;
  final String trustValue;

  const WorkshopFilter({
    this.scope = WorkshopScope.all,
    this.query = '',
    this.batchId = '',
    this.prefix = '',
    this.categoryId = '',
    this.trustValue = '',
  });

  WorkshopFilter copyWith({
    WorkshopScope? scope,
    String? query,
    String? batchId,
    String? prefix,
    String? categoryId,
    String? trustValue,
  }) {
    return WorkshopFilter(
      scope: scope ?? this.scope,
      query: query ?? this.query,
      batchId: batchId ?? this.batchId,
      prefix: prefix ?? this.prefix,
      categoryId: categoryId ?? this.categoryId,
      trustValue: trustValue ?? this.trustValue,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WorkshopFilter &&
      other.scope == scope &&
      other.query == query &&
      other.batchId == batchId &&
      other.prefix == prefix &&
      other.categoryId == categoryId &&
      other.trustValue == trustValue;

  @override
  int get hashCode => Object.hash(scope, query, batchId, prefix, categoryId, trustValue);
}

class WorkshopContact {
  final String id;
  final String displayName;
  final String primaryPhone;
  final String normalizedE164;
  final String operatorPrefix;
  final List<String> tagNames;
  final String importBatchId;

  const WorkshopContact({
    required this.id,
    required this.displayName,
    required this.primaryPhone,
    required this.normalizedE164,
    required this.operatorPrefix,
    required this.tagNames,
    required this.importBatchId,
  });

  PhoneIntelligenceResult get syntax => const PhoneIntelligenceEngine().classify(primaryPhone);

  bool get isUncategorized => tagNames.isEmpty;

  factory WorkshopContact.fromRow(Map<String, Object?> row) {
    final normalized = row['normalized_e164'] as String? ?? '';
    final rawTags = row['tag_names'] as String? ?? '';
    return WorkshopContact(
      id: row['id'] as String? ?? '',
      displayName: row['display_name'] as String? ?? '',
      primaryPhone: row['raw_number'] as String? ?? '',
      normalizedE164: normalized,
      operatorPrefix: const PhoneIntelligenceEngine().classify(row['raw_number'] as String? ?? '').plausible
          ? operatorPrefixOf(normalized) : '',
      tagNames: rawTags.isEmpty
          ? const <String>[]
          : rawTags.split(' | ').where((tag) => tag.trim().isNotEmpty).toList(growable: false),
      importBatchId: row['import_batch_id'] as String? ?? '',
    );
  }
}

class ClassificationBatchResult {
  final ClassificationAction action;
  final String tagName;
  final int affectedCount;

  const ClassificationBatchResult({
    required this.action,
    required this.tagName,
    required this.affectedCount,
  });
}
