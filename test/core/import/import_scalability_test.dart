import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

const _letters = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي';
const _commonFirstNames = <String>[
  'محمد',
  'عبدالله',
  'أحمد',
  'محمود',
  'علي',
  'حسن',
  'حسين',
  'إبراهيم',
  'يوسف',
  'عمر',
  'خالد',
  'مصطفى',
  'ياسر',
  'سعيد',
  'عبد الرحمن',
  'فاطمة',
  'مريم',
  'عائشة',
  'سارة',
  'نورة',
];

String _arabicCode(int value) {
  final buffer = StringBuffer();
  do {
    buffer.write(_letters[value % _letters.length]);
    value ~/= _letters.length;
  } while (value > 0);
  return buffer.toString().padRight(3, 'ا');
}

String _firstName(int index) => index < 2000
    ? _commonFirstNames[index % _commonFirstNames.length]
    : '${_letters[(index ~/ _letters.length) % _letters.length]}${_letters[index % _letters.length]}يان';

String _name(int index) => '${_firstName(index)} الصالحي ${_arabicCode(index)}';
String _phone(int index) => '+96777${index.toString().padLeft(7, '0')}';

void _pass(String name) {
  // Static test labels only; this line is emitted after the assertions.
  // ignore: avoid_print
  print('IMPORT_TEST_PASS test/core/import/import_scalability_test.dart: $name');
}

void main() {
  test(
    'IMPORT_SCALE 5000 existing vs 5000 incoming skewed Arabic stays within 40 comparisons per row',
    () async {
      const count = 5000;
      final existing = List<ExistingEntityForDuplicate>.generate(
        count,
        (index) => ExistingEntityForDuplicate(
          id: 'synthetic-$index',
          displayName: _name(index),
          // The engine must derive its comparison index from the display name,
          // not a legacy search key that may include unrelated search fields.
          normalizedName: 'legacy-search-key',
          normalizedPhones: <String>[_phone(index)],
        ),
      );
      final csv = StringBuffer('Name,Phone,Notes\n');
      for (var index = 0; index < count; index++) {
        final name = index % 5 == 1 ? '${_name(index)}َ' : '${_name(index)}ب';
        final phone = index % 5 == 0 ? '00${_phone(index).substring(1)}' : _phone(index + count);
        csv.writeln('$name,$phone,بيانات اصطناعية');
      }
      final bytes = utf8.encode(csv.toString());
      Future<ImportAnalysis> analyze() => ImportEngine.analyzeBytes(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'synthetic-scale',
        bytes: bytes,
        existing: existing,
      );
      final result = await analyze();
      final metrics = result.metrics;
      expect(result.totalRows, count);
      expect(_commonFirstNames, hasLength(20));
      expect(2000 / count, .4);
      expect(metrics.comparisons, greaterThan(0));
      expect(metrics.comparisons, lessThanOrEqualTo(40 * count));
      expect(metrics.skippedBucketCount, greaterThan(0));
      expect(metrics.parseMs, greaterThan(0));
      expect(metrics.normalizeMs, greaterThan(0));
      expect(metrics.deduplicateMs, greaterThan(0));
      expect(metrics.totalMs, lessThan(30000));
      final laps = metrics.parseMs + metrics.normalizeMs + metrics.deduplicateMs;
      expect(metrics.totalMs, inInclusiveRange(laps, laps + 2));
      expect(result.elapsedMilliseconds, metrics.totalMs);
      expect(metrics.toJson().keys, <String>[
        'comparisons',
        'skippedBucketCount',
        'parseMs',
        'normalizeMs',
        'deduplicateMs',
        'totalMs',
      ]);
      expect(metrics.toJson().values, everyElement(isA<int>()));
      expect(result.exactDuplicateCount, 1000);
      expect(result.createCount, 4000);
      expect(result.reviewCount, 1000);
      expect(result.possibleDuplicateCount, 0);
      expect(result.hasActionableDecisions, isTrue);
      expect(result.candidates.where((candidate) => candidate.matchSearchTruncated), isNotEmpty);
      expect(
        result.candidates
            .where((candidate) => candidate.matchSearchTruncated)
            .every(
              (candidate) => candidate.classification == ImportClassification.exactPhone
                  ? candidate.decision == ImportDecision.review
                  : candidate.decision == ImportDecision.createNew,
            ),
        isTrue,
      );

      // Timing is observational; bounds and skip counts are deterministic.
      final repeated = await analyze();
      expect(repeated.metrics.comparisons, metrics.comparisons);
      expect(repeated.metrics.skippedBucketCount, metrics.skippedBucketCount);
      expect(
        repeated.candidates.map((candidate) => candidate.classification),
        result.candidates.map((candidate) => candidate.classification),
      );

      // Counts and timings only: never print synthetic or real contact data.
      // ignore: avoid_print
      print(
        'IMPORT_SCALE existing=5000 incoming=5000 '
        'comparisons=${metrics.comparisons} skippedBucketCount=${metrics.skippedBucketCount} '
        'parse_ms=${metrics.parseMs} normalize_ms=${metrics.normalizeMs} '
        'deduplicate_ms=${metrics.deduplicateMs} total_ms=${metrics.totalMs}',
      );
      _pass(
        'IMPORT_SCALE 5000 existing vs 5000 incoming skewed Arabic stays within 40 comparisons per row',
      );
    },
  );

  test('canonical phone and comparison-name indexes preserve exact identity precedence', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      existing: const <ExistingEntityForDuplicate>[
        ExistingEntityForDuplicate(
          id: 'phone',
          displayName: 'اسم مختلف',
          normalizedName: 'stale',
          normalizedPhones: <String>['00967 777 123 456'],
        ),
        ExistingEntityForDuplicate(
          id: 'name',
          displayName: 'أَحْمَد ALI',
          normalizedName: 'stale',
          normalizedPhones: <String>['+967770000222'],
        ),
      ],
      rows: <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'احمد ali',
          phones: <ImportPhoneValue>[ImportParsers.phoneValue('٠٧٧٧١٢٣٤٥٦')],
        ),
      ],
    );
    final candidate = analysis.candidates.single;
    expect(candidate.classification, ImportClassification.exactPhone);
    expect(candidate.decision, ImportDecision.review);
    expect(candidate.matches.map((match) => match.existingEntityId), <String>['phone']);
    expect(candidate.postImportReviewSuggested, isTrue);
    expect(candidate.primaryMatch!.existingEntityId, 'phone');
    expect(candidate.primaryMatch!.reason, DuplicateMatchReason.exactE164);
    expect(
      candidate.matches.every((match) => match.reason == DuplicateMatchReason.exactE164),
      isTrue,
    );
  });

  test(
    'oversized database and intra-file fuzzy buckets remain informational without scans',
    () async {
      final analysis = await ImportEngine.analyzeRows(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'synthetic',
        existing: List<ExistingEntityForDuplicate>.generate(
          151,
          (index) => ExistingEntityForDuplicate(
            id: 'existing-$index',
            displayName: 'محمد الف ${_arabicCode(index)}',
            normalizedName: '',
            normalizedPhones: <String>[_phone(index)],
          ),
        ),
        rows: List<ImportContactRow>.generate(
          151,
          (index) => ImportContactRow(
            rowNumber: index + 1,
            displayName: 'محمد باء ${_arabicCode(index)}',
            phones: <ImportPhoneValue>[ImportParsers.phoneValue(_phone(index + 1000))],
          ),
        ),
      );
      expect(analysis.metrics.comparisons, 0);
      expect(analysis.reviewCount, 0);
      expect(analysis.hasActionableDecisions, isTrue);
      expect(analysis.candidates.every((candidate) => candidate.postImportReviewSuggested), isTrue);
      expect(analysis.candidates.every((candidate) => candidate.matches.isEmpty), isTrue);
      expect(analysis.metrics.skippedBucketCount, 2);
      expect(analysis.candidates.every((candidate) => candidate.matchSearchTruncated), isTrue);
      expect(
        analysis.candidates.every((candidate) => candidate.decision == ImportDecision.createNew),
        isTrue,
      );
      expect(
        analysis.candidates.every(
          (candidate) => candidate.classification == ImportClassification.newRecord,
        ),
        isTrue,
      );
    },
  );

  test('exact shared-phone fan-out is bounded without losing the review requirement', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      existing: List<ExistingEntityForDuplicate>.generate(
        500,
        (index) => ExistingEntityForDuplicate(
          id: 'office-$index',
          displayName: 'محمد ${_arabicCode(index)}',
          normalizedName: '',
          normalizedPhones: const <String>['+967777123456'],
        ),
      ),
      rows: <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'وارد مستقل',
          phones: <ImportPhoneValue>[ImportParsers.phoneValue('0777 123 456')],
        ),
      ],
    );
    final candidate = analysis.candidates.single;
    expect(candidate.matches, hasLength(ImportEngine.maxExactMatchesPerRow));
    expect(candidate.classification, ImportClassification.exactPhone);
    expect(candidate.matchSearchTruncated, isTrue);
    expect(candidate.decision, ImportDecision.review);
  });

  test('bounded fuzzy tails consume at most 40 comparisons per incoming row', () async {
    const count = 150;
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      existing: List<ExistingEntityForDuplicate>.generate(
        count,
        (index) => ExistingEntityForDuplicate(
          id: 'existing-$index',
          displayName: 'مح ااااااااااااااا ${_arabicCode(index)}',
          normalizedName: '',
          normalizedPhones: <String>[_phone(index)],
        ),
      ),
      rows: List<ImportContactRow>.generate(
        count,
        (index) => ImportContactRow(
          rowNumber: index + 1,
          displayName: 'مح ببببببببببببببب ${_arabicCode(index)}',
          phones: <ImportPhoneValue>[ImportParsers.phoneValue(_phone(index + 1000))],
        ),
      ),
    );
    expect(analysis.metrics.comparisons, inInclusiveRange(count * 20, count * 40));
    expect(analysis.metrics.skippedBucketCount, 0);
    expect(analysis.reviewCount, 0);
    expect(analysis.hasActionableDecisions, isTrue);
    expect(analysis.candidates.every((candidate) => candidate.matchSearchTruncated), isTrue);
    expect(
      analysis.candidates.every((candidate) => candidate.decision == ImportDecision.createNew),
      isTrue,
    );
  });

  test('pre-normalized rows preserve country and incomplete-phone verdicts', () async {
    final analysis = await ImportEngine.analyzeRows(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      existing: const <ExistingEntityForDuplicate>[
        ExistingEntityForDuplicate(
          id: 'ca',
          displayName: 'مختلف',
          normalizedName: '',
          normalizedPhones: <String>['+15145551234'],
        ),
      ],
      rows: const <ImportContactRow>[
        ImportContactRow(
          rowNumber: 1,
          displayName: 'وارد',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '514 555 1234',
              normalizedE164: '+15145551234',
              isIncomplete: false,
            ),
          ],
        ),
        ImportContactRow(
          rowNumber: 2,
          displayName: 'ناقص',
          phones: <ImportPhoneValue>[
            ImportPhoneValue(
              rawNumber: '123',
              normalizedE164: '',
              isIncomplete: true,
              incompleteReason: 'ناقص',
            ),
          ],
        ),
      ],
    );
    expect(analysis.candidates.first.primaryMatch!.existingEntityId, 'ca');
    expect(analysis.candidates.first.row.phones.single.normalizedE164, '+15145551234');
    expect(analysis.candidates.last.classification, ImportClassification.incompletePhone);
    expect(analysis.candidates.last.row.phones.single.normalizedE164, isEmpty);
  });
}
