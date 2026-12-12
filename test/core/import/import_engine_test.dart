import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

void main() {
  final existing = <ExistingEntityForDuplicate>[
    const ExistingEntityForDuplicate(
      id: 'existing-1',
      displayName: 'أحمد صالح',
      normalizedName: 'احمد صالح',
      normalizedPhones: <String>['+967777123456'],
    ),
  ];

  test('exact E.164 candidates are reviewable and never auto-merged', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'unit.csv',
      existing: existing,
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 2,
          displayName: 'اسم مختلف',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '00967 777 123 456',
              normalizedE164: '+967777123456',
              isIncomplete: false,
            ),
          ],
        ),
      ],
    );
    final candidate = analysis.candidates.single;
    expect(candidate.classification, ImportClassification.exactPhone);
    expect(candidate.primaryMatch?.reason, DuplicateMatchReason.exactE164);
    expect(candidate.decision, ImportDecision.review);
    expect(analysis.hasUnresolvedReview, isTrue);
  });

  test('Arabic name similarity is informational and never an import gate', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.vcf,
      sourceLabel: 'contacts.vcf',
      existing: existing,
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'احمد صالِح',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '+967733000001',
              normalizedE164: '+967733000001',
              isIncomplete: false,
            ),
          ],
        ),
      ],
    );
    final candidate = analysis.candidates.single;
    expect(candidate.classification, ImportClassification.newRecord);
    expect(candidate.matches, isEmpty);
    expect(candidate.postImportReviewSuggested, isTrue);
    expect(candidate.decision, ImportDecision.createNew);
    expect(analysis.hasUnresolvedReview, isFalse);
  });

  test('new rows are ready for import but never inherit a merge decision', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'new.csv',
      existing: existing,
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 2,
          displayName: 'ليان جديدة',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '0777 999 888',
              normalizedE164: '+967777999888',
              isIncomplete: false,
            ),
          ],
        ),
      ],
    );
    expect(analysis.candidates.single.classification, ImportClassification.newRecord);
    expect(analysis.candidates.single.decision, ImportDecision.createNew);
    expect(analysis.candidates.single.decision, isNot(ImportDecision.merge));
  });

  test('detects exact phone duplicates inside the same import file', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.vcf,
      sourceLabel: 'same-file.vcf',
      existing: const <ExistingEntityForDuplicate>[],
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'أحمد صالح',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '0777 123 456',
              normalizedE164: '+967777123456',
              isIncomplete: false,
            ),
          ],
        ),
        ImportContactRow(
          rowNumber: 2,
          displayName: 'اسم مختلف',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '+967777123456',
              normalizedE164: '+967777123456',
              isIncomplete: false,
            ),
          ],
        ),
      ],
    );
    final duplicate = analysis.candidates.last;
    expect(analysis.exactDuplicateCount, 1);
    expect(duplicate.classification, ImportClassification.exactPhone);
    expect(duplicate.decision, ImportDecision.review);
    expect(duplicate.primaryMatch?.isIntraFile, isTrue);
    expect(duplicate.primaryMatch?.existingEntityId, isNull);
    expect(duplicate.primaryMatch?.matchedCandidateId, analysis.candidates.first.candidateId);
  });

  test('intra-file exact normalized and similar Arabic names remain nonblocking hints', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'same-name.csv',
      existing: const <ExistingEntityForDuplicate>[],
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'مريم عبدالله',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '+967733000001',
              normalizedE164: '+967733000001',
              isIncomplete: false,
            ),
          ],
        ),
        ImportContactRow(
          rowNumber: 2,
          displayName: 'مريم عبد الله',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '+967733000002',
              normalizedE164: '+967733000002',
              isIncomplete: false,
            ),
          ],
        ),
        ImportContactRow(
          rowNumber: 3,
          displayName: 'مريم عَبْدالله',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '+967733000003',
              normalizedE164: '+967733000003',
              isIncomplete: false,
            ),
          ],
        ),
      ],
    );
    expect(analysis.possibleDuplicateCount, 0);
    expect(analysis.createCount, 3);
    expect(analysis.postImportReviewCount, 2);
    expect(analysis.candidates[1].postImportReviewSuggested, isTrue);
    expect(analysis.candidates.last.classification, ImportClassification.newRecord);
    expect(analysis.candidates.last.matches, isEmpty);
    expect(analysis.candidates.last.postImportReviewSuggested, isTrue);
    expect(analysis.candidates.last.decision, ImportDecision.createNew);
    expect(analysis.hasUnresolvedReview, isFalse);
  });

  test('service codes are suggested for skipping and have no E.164 identity', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.vcf,
      sourceLabel: 'service.vcf',
      existing: const <ExistingEntityForDuplicate>[],
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'كود خدمة',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '*500*4#',
              isServiceCode: true,
              normalizedE164: '',
              isIncomplete: false,
            ),
          ],
        ),
      ],
    );
    expect(analysis.serviceCodeCount, 1);
    expect(analysis.candidates.single.classification, ImportClassification.serviceCode);
    expect(analysis.candidates.single.decision, ImportDecision.skip);
  });

  test('five thousand mixed Arabic/Yemeni rows are analyzed in the worker isolate', () async {
    final rows = List<ImportContactRow>.generate(
      5000,
      (index) => ImportContactRow(
        rowNumber: index + 2,
        displayName: index.isEven ? 'أَحْمَد $index' : 'مريم $index',
        phones: <ImportPhoneValue>[
          ImportPhoneValue(
            rawNumber: index % 3 == 0
                ? '+967777${index.toString().padLeft(6, '0')}'
                : index % 3 == 1
                    ? '00967777${index.toString().padLeft(6, '0')}'
                    : '0777${index.toString().padLeft(6, '0')}',
            normalizedE164: '+967777${index.toString().padLeft(6, '0')}',
            isIncomplete: false,
          ),
        ],
      ),
    );
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'generated-5000.csv',
      rows: rows,
      existing: const <ExistingEntityForDuplicate>[],
    );
    expect(analysis.totalRows, 5000);
    expect(analysis.candidates, hasLength(5000));
    expect(analysis.candidates.where((item) => item.decision == ImportDecision.merge), isEmpty);
  });
}
