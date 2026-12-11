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
}
