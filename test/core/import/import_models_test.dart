import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

void main() {
  test('overwrite decision and breakdown wire values round-trip', () {
    expect(
      ImportDecisionWire.fromWire(ImportDecision.overwrite.wireValue),
      ImportDecision.overwrite,
    );
    const breakdown = ImportBreakdown(
      newRecords: 3,
      duplicatesSkipped: 2,
      duplicatesMerged: 1,
      duplicatesOverwritten: 4,
      invalidFlagged: 5,
    );
    expect(breakdown.total, 15);
  });

  test('import analysis separates duplicate skips from flagged numbers', () {
    final analysis = ImportAnalysis(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'summary.csv',
      elapsedMilliseconds: 1,
      candidates: <ImportCandidate>[
        const ImportCandidate(
          candidateId: 'new',
          row: ImportContactRow(rowNumber: 1, displayName: 'جديد'),
          classification: ImportClassification.newRecord,
          matches: <DuplicateMatch>[],
          decision: ImportDecision.createNew,
        ),
        const ImportCandidate(
          candidateId: 'duplicate',
          row: ImportContactRow(rowNumber: 2, displayName: 'مكرر'),
          classification: ImportClassification.exactPhone,
          matches: <DuplicateMatch>[],
          decision: ImportDecision.skip,
        ),
        const ImportCandidate(
          candidateId: 'service',
          row: ImportContactRow(rowNumber: 3, displayName: 'خدمة'),
          classification: ImportClassification.serviceCode,
          matches: <DuplicateMatch>[],
          decision: ImportDecision.skip,
        ),
      ],
    );
    final breakdown = analysis.breakdown;
    expect(analysis.duplicateCount, 1);
    expect(analysis.flaggedCount, 1);
    expect(breakdown.newRecords, 1);
    expect(breakdown.duplicatesSkipped, 1);
    expect(breakdown.invalidFlagged, 1);
  });

  test('analysis edits retain non-PII metrics and nonblocking search hints', () {
    const metrics = ImportAnalysisMetrics(
      comparisons: 4,
      skippedBucketCount: 2,
      parseMs: 1,
      normalizeMs: 2,
      deduplicateMs: 3,
      totalMs: 6,
    );
    const candidate = ImportCandidate(
      candidateId: 'row',
      row: ImportContactRow(rowNumber: 1, displayName: 'اصطناعي'),
      classification: ImportClassification.newRecord,
      matches: <DuplicateMatch>[],
      decision: ImportDecision.createNew,
      matchSearchTruncated: true,
      postImportReviewSuggested: true,
    );
    const analysis = ImportAnalysis(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      candidates: <ImportCandidate>[candidate],
      elapsedMilliseconds: 6,
      metrics: metrics,
    );
    expect(ImportCandidate.fromJson(candidate.toJson()).matchSearchTruncated, isTrue);
    expect(ImportCandidate.fromJson(candidate.toJson()).postImportReviewSuggested, isTrue);
    expect(
      ImportCandidate.fromJson(<String, Object?>{
        ...candidate.toJson(),
        'postImportReviewSuggested': null,
      }).postImportReviewSuggested,
      isFalse,
    );
    expect(analysis.postImportReviewCount, 1);
    expect(analysis.reviewCount, 0);
    expect(ImportAnalysisMetrics.fromJson(metrics.toJson()).toJson(), metrics.toJson());
    final edited = analysis.withDecisions(<String>['row'], ImportDecision.skip);
    expect(edited.metrics, same(metrics));
    expect(edited.candidates.single.matchSearchTruncated, isTrue);
    expect(edited.candidates.single.postImportReviewSuggested, isTrue);
    expect(
      analysis.withCandidate(candidate.copyWith(decision: ImportDecision.skip)).metrics,
      same(metrics),
    );
  });

  test('one-tap import skips pending reviews without changing explicit actions or the preview', () {
    const candidate = ImportCandidate(
      candidateId: 'review',
      row: ImportContactRow(rowNumber: 1, displayName: 'اصطناعي'),
      classification: ImportClassification.exactPhone,
      matches: <DuplicateMatch>[],
    );
    final candidates = <ImportCandidate>[
      candidate,
      for (final decision in <ImportDecision>[
        ImportDecision.createNew,
        ImportDecision.merge,
        ImportDecision.overwrite,
        ImportDecision.skip,
      ])
        ImportCandidate(
          candidateId: decision.name,
          row: candidate.row,
          classification: candidate.classification,
          matches: const <DuplicateMatch>[],
          decision: decision,
        ),
    ];
    final preview = ImportAnalysis(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      candidates: candidates,
      elapsedMilliseconds: 0,
    );
    expect(preview.hasActionableDecisions, isTrue);
    final ready = preview.withPendingReviewsSkipped();
    expect(ready.hasUnresolvedReview, isFalse);
    expect(ready.skipCount, 2);
    expect(
      ready.candidates.skip(1).map((item) => item.decision),
      candidates.skip(1).map((item) => item.decision),
    );
    expect(preview.reviewCount, 1);
    expect(ready.metrics, same(preview.metrics));
    const skipped = ImportAnalysis(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      candidates: <ImportCandidate>[],
      elapsedMilliseconds: 0,
    );
    expect(skipped.hasActionableDecisions, isFalse);
  });
}
