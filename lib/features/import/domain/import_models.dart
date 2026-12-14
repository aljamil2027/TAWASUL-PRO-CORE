import '../../../core/identity/identity_models.dart';

/// The four supported local import sources. Values are persisted in SQLCipher,
/// so changing their wire names would make old import history unreadable.
enum ImportSourceType { deviceContacts, vcf, csv, xlsx }

enum ImportJobStatus { preview, committed, rolledBack, failed }

enum ImportAction { inserted, merged, skipped }

enum DuplicateMatchReason { exactE164, exactNormalizedName, similarName }

enum DuplicateCandidateStatus { pending, merged, dismissed }

enum ImportClassification {
  newRecord,
  exactPhone,
  possibleDuplicate,
  incompletePhone,
  noPhone,
  serviceCode,
}

enum ImportDecision { review, createNew, merge, skip, overwrite }

extension ImportSourceTypeWire on ImportSourceType {
  String get wireValue => switch (this) {
        ImportSourceType.deviceContacts => 'device_contacts',
        ImportSourceType.vcf => 'vcf',
        ImportSourceType.csv => 'csv',
        ImportSourceType.xlsx => 'xlsx',
      };

  String get arabicLabel => switch (this) {
        ImportSourceType.deviceContacts => 'جهات اتصال الهاتف',
        ImportSourceType.vcf => 'ملف VCF',
        ImportSourceType.csv => 'ملف CSV',
        ImportSourceType.xlsx => 'ملف Excel',
      };

  static ImportSourceType fromWire(String? value) => switch (value) {
        'device_contacts' => ImportSourceType.deviceContacts,
        'vcf' => ImportSourceType.vcf,
        'xlsx' => ImportSourceType.xlsx,
        _ => ImportSourceType.csv,
      };
}

extension ImportJobStatusWire on ImportJobStatus {
  String get wireValue => switch (this) {
        ImportJobStatus.preview => 'preview',
        ImportJobStatus.committed => 'committed',
        ImportJobStatus.rolledBack => 'rolled_back',
        ImportJobStatus.failed => 'failed',
      };

  static ImportJobStatus fromWire(String? value) => switch (value) {
        'committed' => ImportJobStatus.committed,
        'rolled_back' => ImportJobStatus.rolledBack,
        'failed' => ImportJobStatus.failed,
        _ => ImportJobStatus.preview,
      };
}

extension ImportActionWire on ImportAction {
  String get wireValue => name;

  static ImportAction fromWire(String? value) => switch (value) {
        'merged' => ImportAction.merged,
        'skipped' => ImportAction.skipped,
        _ => ImportAction.inserted,
      };
}

extension DuplicateReasonWire on DuplicateMatchReason {
  String get wireValue => switch (this) {
        DuplicateMatchReason.exactE164 => 'exact_e164',
        DuplicateMatchReason.exactNormalizedName => 'exact_normalized_name',
        DuplicateMatchReason.similarName => 'similar_name',
      };

  static DuplicateMatchReason fromWire(String? value) => switch (value) {
        'exact_e164' => DuplicateMatchReason.exactE164,
        'similar_name' => DuplicateMatchReason.similarName,
        _ => DuplicateMatchReason.exactNormalizedName,
      };
}

extension DuplicateStatusWire on DuplicateCandidateStatus {
  String get wireValue => name;

  static DuplicateCandidateStatus fromWire(String? value) => switch (value) {
        'merged' => DuplicateCandidateStatus.merged,
        'dismissed' => DuplicateCandidateStatus.dismissed,
        _ => DuplicateCandidateStatus.pending,
      };
}

extension ImportClassificationWire on ImportClassification {
  String get wireValue => switch (this) {
        ImportClassification.newRecord => 'new_record',
        ImportClassification.exactPhone => 'exact_phone',
        ImportClassification.possibleDuplicate => 'possible_duplicate',
        ImportClassification.incompletePhone => 'incomplete_phone',
        ImportClassification.noPhone => 'no_phone',
        ImportClassification.serviceCode => 'service_code',
      };

  static ImportClassification fromWire(String? value) => switch (value) {
        'exact_phone' => ImportClassification.exactPhone,
        'possible_duplicate' => ImportClassification.possibleDuplicate,
        'incomplete_phone' => ImportClassification.incompletePhone,
        'no_phone' => ImportClassification.noPhone,
        'service_code' => ImportClassification.serviceCode,
        _ => ImportClassification.newRecord,
      };
}

extension ImportDecisionWire on ImportDecision {
  String get wireValue => name;

  static ImportDecision fromWire(String? value) => switch (value) {
        'createNew' => ImportDecision.createNew,
        'merge' => ImportDecision.merge,
        'skip' => ImportDecision.skip,
        'overwrite' => ImportDecision.overwrite,
        _ => ImportDecision.review,
      };
}

class ImportPhoneValue {
  final String rawNumber;
  final String label;
  final String normalizedE164;
  final bool isIncomplete;
  final bool isServiceCode;
  final String? incompleteReason;

  const ImportPhoneValue({
    required this.rawNumber,
    this.label = 'mobile',
    required this.normalizedE164,
    required this.isIncomplete,
    this.isServiceCode = false,
    this.incompleteReason,
  });

  bool get isUsable => normalizedE164.isNotEmpty && !isIncomplete && !isServiceCode;

  Map<String, Object?> toJson() => <String, Object?>{
    'rawNumber': rawNumber,
    'label': label,
    'normalizedE164': normalizedE164,
    'isIncomplete': isIncomplete,
    'isServiceCode': isServiceCode,
    'incompleteReason': incompleteReason,
  };

  factory ImportPhoneValue.fromJson(Map<String, Object?> json) {
    return ImportPhoneValue(
      rawNumber: json['rawNumber'] as String? ?? '',
      label: json['label'] as String? ?? 'mobile',
      normalizedE164: json['normalizedE164'] as String? ?? '',
      isIncomplete: json['isIncomplete'] as bool? ?? false,
      isServiceCode: json['isServiceCode'] as bool? ?? false,
      incompleteReason: json['incompleteReason'] as String?,
    );
  }
}

class ImportContactRow {
  final List<String> emails;
  final int rowNumber;
  final String displayName;
  final String givenName;
  final String familyName;
  final String organization;
  final String notes;
  final List<ImportPhoneValue> phones;
  final List<String> tags;

  const ImportContactRow({
    this.emails = const <String>[],
    required this.rowNumber,
    required this.displayName,
    this.givenName = '',
    this.familyName = '',
    this.organization = '',
    this.notes = '',
    this.phones = const <ImportPhoneValue>[],
    this.tags = const <String>[],
  });

  bool get hasUsablePhone => phones.any((phone) => phone.isUsable);
  bool get hasServiceCode => phones.any((phone) => phone.isServiceCode);
  bool get hasIncompletePhone => phones.any((phone) => phone.isIncomplete);
  bool get hasNoPhone => phones.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'emails': emails,
    'rowNumber': rowNumber,
    'displayName': displayName,
    'givenName': givenName,
    'familyName': familyName,
    'organization': organization,
    'notes': notes,
    'phones': phones.map((phone) => phone.toJson()).toList(growable: false),
    'tags': tags,
  };

  factory ImportContactRow.fromJson(Map<String, Object?> json) {
    final rawPhones = (json['phones'] as List<Object?>? ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(
          (phone) =>
              ImportPhoneValue.fromJson(phone.map((key, value) => MapEntry(key.toString(), value))),
        )
        .toList(growable: false);
    return ImportContactRow(
      emails: (json['emails'] as List<Object?>? ?? const <Object?>[]).whereType<String>().toList(),
      rowNumber: json['rowNumber'] as int? ?? 0,
      displayName: json['displayName'] as String? ?? '',
      givenName: json['givenName'] as String? ?? '',
      familyName: json['familyName'] as String? ?? '',
      organization: json['organization'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      phones: rawPhones,
      tags: (json['tags'] as List<Object?>? ?? const <Object?>[])
          .whereType<String>()
          .toList(growable: false),
    );
  }
}

/// A compact snapshot passed to the duplicate detector isolate. It contains
/// no database handles, Flutter objects, or secrets.
class ExistingEntityForDuplicate {
  final String id;
  final String displayName;
  final String normalizedName;
  final List<String> normalizedPhones;

  const ExistingEntityForDuplicate({
    required this.id,
    required this.displayName,
    required this.normalizedName,
    required this.normalizedPhones,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'displayName': displayName,
        'normalizedName': normalizedName,
        'normalizedPhones': normalizedPhones,
      };

  factory ExistingEntityForDuplicate.fromJson(Map<String, Object?> json) {
    return ExistingEntityForDuplicate(
      id: json['id'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '',
      normalizedName: json['normalizedName'] as String? ?? '',
      normalizedPhones: (json['normalizedPhones'] as List<Object?>? ?? const <Object?>[])
          .whereType<String>()
          .toList(growable: false),
    );
  }
}

class DuplicateMatch {
  final String? existingEntityId;
  final String? matchedCandidateId;
  final String existingDisplayName;
  final DuplicateMatchReason reason;
  final double confidenceScore;
  final String? matchingE164;

  const DuplicateMatch({
    this.existingEntityId,
    this.matchedCandidateId,
    required this.existingDisplayName,
    required this.reason,
    required this.confidenceScore,
    this.matchingE164,
  });

  bool get isIntraFile => matchedCandidateId != null;

  Map<String, Object?> toJson() => <String, Object?>{
        'existingEntityId': existingEntityId,
        'matchedCandidateId': matchedCandidateId,
        'existingDisplayName': existingDisplayName,
        'reason': reason.wireValue,
        'confidenceScore': confidenceScore,
        'matchingE164': matchingE164,
      };

  factory DuplicateMatch.fromJson(Map<String, Object?> json) {
    return DuplicateMatch(
      existingEntityId: json['existingEntityId'] as String?,
      matchedCandidateId: json['matchedCandidateId'] as String?,
      existingDisplayName: json['existingDisplayName'] as String? ?? '',
      reason: DuplicateReasonWire.fromWire(json['reason'] as String?),
      confidenceScore: (json['confidenceScore'] as num?)?.toDouble() ?? 0,
      matchingE164: json['matchingE164'] as String?,
    );
  }
}

class ImportCandidate {
  final String? representedBy;
  final String candidateId;
  final ImportContactRow row;
  final ImportClassification classification;
  final List<DuplicateMatch> matches;
  final ImportDecision decision;

  /// Informational search limit, never an import gate by itself. Only an
  /// actual usable-phone match may require a duplicate decision.
  final bool matchSearchTruncated;

  /// Name-only findings belong to post-import Duplicate Review, not merging
  /// or blocking the import preview. This flag contains no contact data.
  final bool postImportReviewSuggested;

  const ImportCandidate({
    this.representedBy,
    required this.candidateId,
    required this.row,
    required this.classification,
    required this.matches,
    this.decision = ImportDecision.review,
    this.matchSearchTruncated = false,
    this.postImportReviewSuggested = false,
  });

  bool get requiredContact => representedBy == null &&
      (classification == ImportClassification.noPhone || classification == ImportClassification.incompletePhone);

  DuplicateMatch? get primaryMatch => matches.isEmpty ? null : matches.first;

  ImportCandidate copyWith({
    String? representedBy,
    ImportDecision? decision,
    List<DuplicateMatch>? matches,
    ImportClassification? classification,
  }) {
    return ImportCandidate(
      representedBy: representedBy ?? this.representedBy,
      candidateId: candidateId,
      row: row,
      classification: classification ?? this.classification,
      matches: matches ?? this.matches,
      decision: decision ?? this.decision,
      matchSearchTruncated: matchSearchTruncated,
      postImportReviewSuggested: postImportReviewSuggested,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'candidateId': candidateId,
    'row': row.toJson(),
    'classification': classification.wireValue,
    'matches': matches.map((match) => match.toJson()).toList(growable: false),
    'decision': decision.wireValue,
    'matchSearchTruncated': matchSearchTruncated,
    'postImportReviewSuggested': postImportReviewSuggested,
  };

  factory ImportCandidate.fromJson(Map<String, Object?> json) {
    final rawMatches = (json['matches'] as List<Object?>? ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(
          (match) =>
              DuplicateMatch.fromJson(match.map((key, value) => MapEntry(key.toString(), value))),
        )
        .toList(growable: false);
    return ImportCandidate(
      candidateId: json['candidateId'] as String? ?? '',
      row: ImportContactRow.fromJson(
        (json['row'] as Map<Object?, Object?>? ?? const <Object?, Object?>{}).map(
          (key, value) => MapEntry(key.toString(), value),
        ),
      ),
      classification: ImportClassificationWire.fromWire(json['classification'] as String?),
      matches: rawMatches,
      decision: ImportDecisionWire.fromWire(json['decision'] as String?),
      matchSearchTruncated: json['matchSearchTruncated'] as bool? ?? false,
      postImportReviewSuggested: json['postImportReviewSuggested'] as bool? ?? false,
    );
  }
}

/// Counts and delta-lap timings only. Never add source labels, contact data,
/// entity IDs, bucket keys, or exception messages to these metrics.
class ImportAnalysisMetrics {
  final int comparisons;
  final int skippedBucketCount;
  final int parseMs;
  final int normalizeMs;
  final int deduplicateMs;
  final int totalMs;

  const ImportAnalysisMetrics({
    this.comparisons = 0,
    this.skippedBucketCount = 0,
    this.parseMs = 0,
    this.normalizeMs = 0,
    this.deduplicateMs = 0,
    this.totalMs = 0,
  });

  Map<String, int> toJson() => <String, int>{
    'comparisons': comparisons,
    'skippedBucketCount': skippedBucketCount,
    'parseMs': parseMs,
    'normalizeMs': normalizeMs,
    'deduplicateMs': deduplicateMs,
    'totalMs': totalMs,
  };

  factory ImportAnalysisMetrics.fromJson(Map<String, Object?> json) {
    int count(String key) => (json[key] as num?)?.toInt() ?? 0;
    return ImportAnalysisMetrics(
      comparisons: count('comparisons'),
      skippedBucketCount: count('skippedBucketCount'),
      parseMs: count('parseMs'),
      normalizeMs: count('normalizeMs'),
      deduplicateMs: count('deduplicateMs'),
      totalMs: count('totalMs'),
    );
  }
}

/// Deliberately generous ceilings for mid-range Android devices. Tests can
/// shorten them without changing production behavior or adding a dependency.
class ImportTimeouts {
  final Duration contacts;
  final Duration snapshot;
  final Duration analysis;

  const ImportTimeouts({
    this.contacts = const Duration(minutes: 3),
    this.snapshot = const Duration(minutes: 3),
    this.analysis = const Duration(minutes: 10),
  });
}

class ImportAnalysis {
  final ImportSourceType sourceType;
  final String sourceLabel;
  final List<ImportCandidate> candidates;
  final int elapsedMilliseconds;
  final ImportAnalysisMetrics metrics;

  const ImportAnalysis({
    required this.sourceType,
    required this.sourceLabel,
    required this.candidates,
    required this.elapsedMilliseconds,
    this.metrics = const ImportAnalysisMetrics(),
  });

  int get alreadyImported => candidates.where((c) => c.representedBy != null).length;
  int get totalRows => candidates.length;
  int get newCount =>
      candidates.where((item) => item.classification == ImportClassification.newRecord).length;
  int get exactDuplicateCount =>
      candidates.where((item) => item.classification == ImportClassification.exactPhone).length;
  int get possibleDuplicateCount => candidates
      .where((item) => item.classification == ImportClassification.possibleDuplicate)
      .length;
  int get incompletePhoneCount => candidates
      .where((item) => item.classification == ImportClassification.incompletePhone)
      .length;
  int get noPhoneCount =>
      candidates.where((item) => item.classification == ImportClassification.noPhone).length;
  int get serviceCodeCount =>
      candidates.where((item) => item.classification == ImportClassification.serviceCode).length;
  int get reviewCount => candidates.where((item) => item.decision == ImportDecision.review).length;
  int get createCount =>
      candidates.where((item) => item.decision == ImportDecision.createNew).length;
  int get mergeCount => candidates.where((item) => item.decision == ImportDecision.merge).length;
  int get skipCount => candidates.where((item) => item.decision == ImportDecision.skip).length;
  int get overwriteCount =>
      candidates.where((item) => item.decision == ImportDecision.overwrite).length;
  int get duplicateCount => exactDuplicateCount + possibleDuplicateCount;
  int get flaggedCount => incompletePhoneCount + noPhoneCount + serviceCodeCount;
  bool get hasUnresolvedReview => candidates.any((item) => item.decision == ImportDecision.review);
  int get postImportReviewCount =>
      candidates.where((item) => item.postImportReviewSuggested).length;
  bool get hasActionableDecisions => candidates.any(
    (item) =>
        item.decision == ImportDecision.createNew ||
        item.decision == ImportDecision.merge ||
        item.decision == ImportDecision.overwrite,
  );

  // Parser defaults are conservative. Unrepresented contact rows are not
  // duplicate decisions and must never inherit the parser's skip verdict.
  ImportAnalysis withRequiredContacts() {
    if (!candidates.any((c) => c.requiredContact && c.decision != ImportDecision.createNew)) return this;
    return ImportAnalysis(
      sourceType: sourceType, sourceLabel: sourceLabel, metrics: metrics,
      elapsedMilliseconds: elapsedMilliseconds,
      candidates: [for (final c in candidates)
        if (c.requiredContact) c.copyWith(decision: ImportDecision.createNew) else c],
    );
  }

  ImportAnalysis get commitPlan => withRequiredContacts().withPendingReviewsSkipped();

  /// One-tap import never merges by implication. Unchosen phone duplicates
  /// are explicitly skipped; existing persistence/rollback guards stay intact.
  ImportAnalysis withPendingReviewsSkipped() => hasUnresolvedReview
      ? withDecisions(
          candidates
              .where((item) => item.decision == ImportDecision.review)
              .map((item) => item.candidateId),
          ImportDecision.skip,
        )
      : this;

  ImportBreakdown get breakdown {
    final duplicateSkipped = candidates
        .where(
          (item) =>
              item.decision == ImportDecision.skip &&
              (item.classification == ImportClassification.exactPhone ||
                  item.classification == ImportClassification.possibleDuplicate),
        )
        .length;
    return ImportBreakdown(
      newRecords: createCount,
      skipped: skipCount,
      duplicatesSkipped: duplicateSkipped,
      duplicatesMerged: mergeCount,
      duplicatesOverwritten: overwriteCount,
      invalidFlagged: flaggedCount,
    );
  }

  ImportAnalysis withCandidate(ImportCandidate candidate) {
    return ImportAnalysis(
      sourceType: sourceType,
      sourceLabel: sourceLabel,
      candidates: candidates
          .map((item) => item.candidateId == candidate.candidateId ? candidate : item)
          .toList(growable: false),
      elapsedMilliseconds: elapsedMilliseconds,
      metrics: metrics,
    );
  }

  ImportAnalysis withDecisions(Iterable<String> candidateIds, ImportDecision decision) {
    final ids = candidateIds.toSet();
    return ImportAnalysis(
      sourceType: sourceType,
      sourceLabel: sourceLabel,
      candidates: candidates
          .map((item) => ids.contains(item.candidateId) ? item.copyWith(decision: decision) : item)
          .toList(growable: false),
      elapsedMilliseconds: elapsedMilliseconds,
      metrics: metrics,
    );
  }
}

class ImportJobRecord {
  final String id;
  final ImportSourceType sourceType;
  final String sourceLabel;
  final ImportJobStatus status;
  /// The resumable rollback phase. It is separate from [status] so an older
  /// database can be upgraded without rebuilding its import_jobs CHECK
  /// constraint: idle, rolling_back, or completed.
  final String rollbackState;
  final int totalRows;
  final int insertedCount;
  final int mergedCount;
  final int skippedCount;
  final int overwrittenCount;
  final int duplicateSkippedCount;
  final int flaggedCount;
  final String createdAtUtc;
  final String? committedAtUtc;
  final String? rolledBackAtUtc;

  const ImportJobRecord({
    required this.id,
    required this.sourceType,
    required this.sourceLabel,
    required this.status,
    this.rollbackState = 'idle',
    required this.totalRows,
    required this.insertedCount,
    required this.mergedCount,
    required this.skippedCount,
    this.overwrittenCount = 0,
    this.duplicateSkippedCount = 0,
    this.flaggedCount = 0,
    required this.createdAtUtc,
    required this.committedAtUtc,
    required this.rolledBackAtUtc,
  });

  factory ImportJobRecord.fromRow(Map<String, Object?> row) {
    return ImportJobRecord(
      id: row['id'] as String? ?? '',
      sourceType: ImportSourceTypeWire.fromWire(row['source_type'] as String?),
      sourceLabel: row['source_label'] as String? ?? '',
      status: ImportJobStatusWire.fromWire(row['status'] as String?),
      rollbackState: row['rollback_state'] as String? ?? 'idle',
      totalRows: row['total_rows'] as int? ?? 0,
      insertedCount: row['inserted_count'] as int? ?? 0,
      mergedCount: row['merged_count'] as int? ?? 0,
      skippedCount: row['skipped_count'] as int? ?? 0,
      overwrittenCount: row['overwritten_count'] as int? ?? 0,
      duplicateSkippedCount: row['duplicate_skipped_count'] as int? ?? 0,
      flaggedCount: row['flagged_count'] as int? ?? 0,
      createdAtUtc: row['created_at_utc'] as String? ?? '',
      committedAtUtc: row['committed_at_utc'] as String?,
      rolledBackAtUtc: row['rolled_back_at_utc'] as String?,
    );
  }

  ImportBreakdown get breakdown => ImportBreakdown(
        newRecords: insertedCount,
        skipped: skippedCount,
        duplicatesSkipped: duplicateSkippedCount,
        duplicatesMerged: mergedCount,
        duplicatesOverwritten: overwrittenCount,
        invalidFlagged: flaggedCount,
      );
}

/// A pre/post import summary. [invalidFlagged] covers incomplete, missing,
/// and service-code numbers; duplicate counters only describe exact or
/// possible duplicate candidates.
class ImportBreakdown {
  final int newRecords;
  final int skipped;
  final int duplicatesSkipped;
  final int duplicatesMerged;
  final int duplicatesOverwritten;
  final int invalidFlagged;

  const ImportBreakdown({
    required this.newRecords,
    int? skipped,
    required this.duplicatesSkipped,
    required this.duplicatesMerged,
    required this.duplicatesOverwritten,
    required this.invalidFlagged,
  }) : skipped = skipped ?? duplicatesSkipped + invalidFlagged;

  // Flagged is an overlapping diagnostic, not another source-row outcome.
  int get total => newRecords + skipped + duplicatesMerged + duplicatesOverwritten;

  String get summary => 'جديد $newRecords • تخطي $skipped • دمج $duplicatesMerged • '
      'استبدال $duplicatesOverwritten • معلّم $invalidFlagged';
}

class ImportProgress {
  final int processed;
  final int total;
  final String phase;

  const ImportProgress({
    required this.processed,
    required this.total,
    required this.phase,
  });

  String get arabicPhase => switch (phase) {
        'parse' => 'قراءة المصدر',
        'normalize' => 'التطبيع والفهرسة',
        'deduplicate' => 'التحليل',
        _ => phase,
      };

  double get fraction => total == 0 ? 0 : (processed / total).clamp(0, 1).toDouble();
}

/// Used by the device-contacts adapter and intentionally mirrors only the
/// fields the local import engine is allowed to read.
class DeviceContactInput {
  final String displayName;
  final String givenName;
  final String familyName;
  final String organization;
  final String notes;
  final List<ImportPhoneInput> phones;
  final List<String> tags;

  const DeviceContactInput({
    required this.displayName,
    this.givenName = '',
    this.familyName = '',
    this.organization = '',
    this.notes = '',
    this.phones = const <ImportPhoneInput>[],
    this.tags = const <String>[],
  });
}

class ImportPhoneInput {
  final String number;
  final String label;

  const ImportPhoneInput({required this.number, this.label = 'mobile'});
}

/// Identity helper used by the persistence layer. It avoids depending on
/// application UI models when a source is committed in a background batch.
class ImportEntityDraft {
  final String displayName;
  final String givenName;
  final String familyName;
  final String organization;
  final String notes;
  final List<ImportPhoneValue> phones;

  const ImportEntityDraft({
    required this.displayName,
    required this.givenName,
    required this.familyName,
    required this.organization,
    required this.notes,
    required this.phones,
  });

  EntityDraft toEntityDraft() {
    return EntityDraft(
      displayName: displayName,
      givenName: givenName,
      familyName: familyName,
      organizationName: organization,
      notes: notes,
      phones: phones
          .where((phone) => phone.normalizedE164.isNotEmpty)
          .map((phone) => PhoneDraft(
                rawNumber: phone.rawNumber,
                label: phone.label,
                isPrimary: phone == phones.firstWhere(
                  (item) => item.normalizedE164.isNotEmpty,
                  orElse: () => phone,
                ),
              ))
          .toList(growable: false),
    );
  }
}
