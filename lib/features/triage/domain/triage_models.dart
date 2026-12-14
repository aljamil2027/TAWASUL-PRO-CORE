import '../../import/domain/import_models.dart';

/// Reasons a number is held in the triage queue instead of being imported as
/// an active contact. Wire values are persisted in SQLCipher.
enum TriageIssueType { incompletePhone, noPhone, serviceCode, ambiguousDuplicate }

enum TriageItemStatus { pending, promoted, deleted }

enum ServiceChoice { kept, archived, excluded }

enum TriageIssueFilter {
  all,
  incompletePhone,
  noPhone,
  serviceCode,
  ambiguousDuplicate,
  kept,
  archived,
  excluded,
}

extension TriageIssueTypeWire on TriageIssueType {
  String get wireValue => switch (this) {
        TriageIssueType.incompletePhone => 'incomplete_phone',
        TriageIssueType.noPhone => 'no_phone',
        TriageIssueType.serviceCode => 'service_code',
        TriageIssueType.ambiguousDuplicate => 'ambiguous_duplicate',
      };

  String get arabicLabel => switch (this) {
        TriageIssueType.incompletePhone => 'رقم غير مكتمل',
        TriageIssueType.noPhone => 'بدون رقم',
        TriageIssueType.serviceCode => 'كود خدمة',
        TriageIssueType.ambiguousDuplicate => 'تطابق غامض',
      };

  static TriageIssueType fromWire(String? value) => switch (value) {
        'no_phone' => TriageIssueType.noPhone,
        'service_code' => TriageIssueType.serviceCode,
        'ambiguous_duplicate' => TriageIssueType.ambiguousDuplicate,
        _ => TriageIssueType.incompletePhone,
      };

  static TriageIssueType? fromClassification(ImportClassification classification) =>
      switch (classification) {
        ImportClassification.incompletePhone => TriageIssueType.incompletePhone,
        ImportClassification.noPhone => TriageIssueType.noPhone,
        ImportClassification.serviceCode => TriageIssueType.serviceCode,
        ImportClassification.possibleDuplicate => TriageIssueType.ambiguousDuplicate,
        ImportClassification.newRecord || ImportClassification.exactPhone => null,
      };
}

extension TriageIssueFilterWire on TriageIssueFilter {
  TriageIssueType? get issueType => switch (this) {
        TriageIssueFilter.all => null,
        TriageIssueFilter.incompletePhone => TriageIssueType.incompletePhone,
        TriageIssueFilter.noPhone => TriageIssueType.noPhone,
        TriageIssueFilter.kept || TriageIssueFilter.archived || TriageIssueFilter.excluded ||
        TriageIssueFilter.serviceCode => TriageIssueType.serviceCode,
        TriageIssueFilter.ambiguousDuplicate => TriageIssueType.ambiguousDuplicate,
      };

  String get arabicLabel => switch (this) {
        TriageIssueFilter.all => 'كل الحالات',
        TriageIssueFilter.incompletePhone => 'غير مكتمل',
        TriageIssueFilter.noPhone => 'بدون رقم',
        TriageIssueFilter.serviceCode => 'أكواد خدمة',
        TriageIssueFilter.kept => 'أرقام الخدمات',
        TriageIssueFilter.archived => 'المؤرشفة',
        TriageIssueFilter.excluded => 'المستبعدة',
        TriageIssueFilter.ambiguousDuplicate => 'تطابق غامض',
      };
}

extension TriageItemStatusWire on TriageItemStatus {
  String get wireValue => name;

  static TriageItemStatus fromWire(String? value) => switch (value) {
        'promoted' => TriageItemStatus.promoted,
        'deleted' => TriageItemStatus.deleted,
        _ => TriageItemStatus.pending,
      };
}

class NumberTriageItem {
  final String id;
  final String? jobId;
  final ImportSourceType sourceType;
  final String sourceLabel;
  final String sourceCandidateId;
  final String displayName;
  final String rawNumber;
  final String normalizedE164;
  final TriageIssueType issueType;
  final TriageItemStatus status;
  final String? entityId;
  final String? sourceRowJson;
  final String createdAtUtc;
  final String? resolvedAtUtc;

  const NumberTriageItem({
    required this.id,
    this.jobId,
    required this.sourceType,
    required this.sourceLabel,
    required this.sourceCandidateId,
    required this.displayName,
    required this.rawNumber,
    required this.normalizedE164,
    required this.issueType,
    this.status = TriageItemStatus.pending,
    this.entityId,
    this.sourceRowJson,
    required this.createdAtUtc,
    this.resolvedAtUtc,
  });

  String get issueLabel => issueType.arabicLabel;

  NumberTriageItem copyWith({
    TriageItemStatus? status,
    String? rawNumber,
    String? normalizedE164,
    String? entityId,
    String? resolvedAtUtc,
  }) {
    return NumberTriageItem(
      id: id,
      jobId: jobId,
      sourceType: sourceType,
      sourceLabel: sourceLabel,
      sourceCandidateId: sourceCandidateId,
      displayName: displayName,
      rawNumber: rawNumber ?? this.rawNumber,
      normalizedE164: normalizedE164 ?? this.normalizedE164,
      issueType: issueType,
      status: status ?? this.status,
      entityId: entityId ?? this.entityId,
      sourceRowJson: sourceRowJson,
      createdAtUtc: createdAtUtc,
      resolvedAtUtc: resolvedAtUtc ?? this.resolvedAtUtc,
    );
  }

  factory NumberTriageItem.fromRow(Map<String, Object?> row) {
    return NumberTriageItem(
      id: row['id'] as String? ?? '',
      jobId: row['job_id'] as String?,
      sourceType: ImportSourceTypeWire.fromWire(row['source_type'] as String?),
      sourceLabel: row['source_label'] as String? ?? '',
      sourceCandidateId: row['source_candidate_id'] as String? ?? '',
      displayName: row['display_name'] as String? ?? '',
      rawNumber: row['raw_number'] as String? ?? '',
      normalizedE164: row['normalized_e164'] as String? ?? '',
      issueType: TriageIssueTypeWire.fromWire(row['issue_type'] as String?),
      status: TriageItemStatusWire.fromWire(row['status'] as String?),
      entityId: row['entity_id'] as String?,
      sourceRowJson: row['source_row_json'] as String?,
      createdAtUtc: row['created_at_utc'] as String? ?? '',
      resolvedAtUtc: row['resolved_at_utc'] as String?,
    );
  }
}
