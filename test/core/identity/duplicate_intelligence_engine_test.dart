import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/identity/duplicate_intelligence_engine.dart';

void main() {
  test('plain DTO analysis runs all tiers without initiating a merge', () async {
    const engine = DuplicateIntelligenceEngine();
    final result = await engine.analyze(const <DuplicateCandidateInput>[
      DuplicateCandidateInput(id: 'phone-a', displayName: 'اسم أول', normalizedPhones: <String>['+967700000001']),
      DuplicateCandidateInput(id: 'phone-b', displayName: 'اسم مختلف', normalizedPhones: <String>['+967700000001']),
      DuplicateCandidateInput(id: 'name-a', displayName: 'أحمد علي'),
      DuplicateCandidateInput(id: 'name-b', displayName: 'أحمد عاي'),
      DuplicateCandidateInput(id: 'data-a', displayName: 'اسم ثابت', normalizedPhones: <String>['+967700000002']),
      DuplicateCandidateInput(id: 'data-b', displayName: 'اسم ثابت', normalizedPhones: <String>['+967700000003']),
      DuplicateCandidateInput(id: 'near-a', displayName: 'اسم بعيد أ', normalizedPhones: <String>['+967777123456']),
      DuplicateCandidateInput(id: 'near-b', displayName: 'اسم بعيد ب', normalizedPhones: <String>['+967777123457']),
      DuplicateCandidateInput(id: 'follow-up', displayName: '', needsFollowUp: true),
    ]);
    expect(result.candidates.any((item) => item.tier == DuplicateTier.tier1ExactPhone), isTrue);
    expect(result.candidates.any((item) => item.tier == DuplicateTier.tier2NameReview), isTrue);
    expect(result.candidates.any((item) => item.tier == DuplicateTier.tier3DataReview), isTrue);
    expect(result.candidates.any((item) => item.reasonCode == 'near_phone_review_only'), isTrue);
    expect(result.tier4EntityIds, contains('follow-up'));
    expect(result.candidates.every((item) => item.firstEntityId != item.secondEntityId), isTrue);
  });

  test('planted name-variant recall is at least ninety-five percent', () async {
    const engine = DuplicateIntelligenceEngine();
    final inputs = <DuplicateCandidateInput>[];
    final expectedPairs = <String>{};
    for (var index = 0; index < 50; index++) {
      final firstId = 'planted-a-$index';
      final secondId = 'planted-b-$index';
      inputs.add(DuplicateCandidateInput(
        id: firstId,
        displayName: 'UniquePlant${index}Alpha',
        normalizedPhones: <String>['+967700${index.toString().padLeft(6, '0')}'],
      ));
      inputs.add(DuplicateCandidateInput(
        id: secondId,
        displayName: 'UniquePlant${index}Alphb',
        normalizedPhones: <String>['+967701${index.toString().padLeft(6, '0')}'],
      ));
      expectedPairs.add('$firstId/$secondId');
    }
    final result = await engine.analyze(inputs);
    final actualPairs = result.candidates
        .map((candidate) => '${candidate.firstEntityId}/${candidate.secondEntityId}')
        .toSet();
    expect(actualPairs.intersection(expectedPairs).length / expectedPairs.length, greaterThanOrEqualTo(0.95));
  });

  test('oversized buckets are counted without returning identifying text', () async {
    const engine = DuplicateIntelligenceEngine();
    final input = List<DuplicateCandidateInput>.generate(
      151,
      (index) => DuplicateCandidateInput(
        id: 'synthetic-$index',
        displayName: 'Synthetic Block Name',
      ),
      growable: false,
    );
    final result = await engine.analyze(input);
    expect(result.skippedBucketCount, greaterThan(0));
    expect(result.fineGrainedComparisons, 0);
    expect(result.toString(), isNot(contains('Synthetic Block Name')));
  });

  test('bounded deterministic scale counts and median ratio', () async {
    const engine = DuplicateIntelligenceEngine();
    Future<(int, int)> measure(int length) async {
      final input = List<DuplicateCandidateInput>.generate(
        length,
        (index) => DuplicateCandidateInput(
          id: 'entity-$index',
          displayName: 'SyntheticName${index.toString().padLeft(5, '0')}',
          normalizedPhones: <String>['+967${index.toString().padLeft(9, '0')}'],
        ),
        growable: false,
      );
      final durations = <int>[];
      var comparisons = 0;
      for (var repetition = 0; repetition < 3; repetition++) {
        final stopwatch = Stopwatch()..start();
        final result = await engine.analyze(input);
        stopwatch.stop();
        durations.add(stopwatch.elapsedMilliseconds);
        comparisons = result.fineGrainedComparisons;
        expect(comparisons, lessThanOrEqualTo(40 * length));
      }
      durations.sort();
      return (comparisons, durations[1]);
    }

    final fiveThousand = await measure(5000);
    final tenThousand = await measure(10000);
    // ignore: avoid_print
    print('DUPLICATE_SCALE comparisons_5000=${fiveThousand.$1} comparisons_10000=${tenThousand.$1} median_ms_5000=${fiveThousand.$2} median_ms_10000=${tenThousand.$2}');
    if (fiveThousand.$2 >= 50 && tenThousand.$2 >= 50) {
      expect(tenThousand.$2 / fiveThousand.$2, lessThan(3.0));
    }
  });
}
