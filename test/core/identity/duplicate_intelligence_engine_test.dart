import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/identity/duplicate_intelligence_engine.dart';
import 'package:tawasul_pro/core/phone/phone_intelligence_engine.dart';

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

  test('planted duplicate recall reports Tier 1 and Tier 2 values', () async {
    const engine = DuplicateIntelligenceEngine();
    final inputs = <DuplicateCandidateInput>[];
    final expectedTier1 = <String>{};
    final expectedTier2 = <String>{};
    for (var index = 0; index < 50; index++) {
      final suffix = index.toString().padLeft(3, '0');
      final exactA = 'tier1-a-$suffix';
      final exactB = 'tier1-b-$suffix';
      inputs.add(DuplicateCandidateInput(
        id: exactA,
        displayName: 'Exact Phone Contact A $suffix',
        normalizedPhones: <String>['+96777000${index.toString().padLeft(4, '0')}'],
      ));
      inputs.add(DuplicateCandidateInput(
        id: exactB,
        displayName: 'Exact Phone Contact B $suffix',
        normalizedPhones: <String>['+96777000${index.toString().padLeft(4, '0')}'],
      ));
      expectedTier1.add('$exactA/$exactB');

      final nameA = 'tier2-a-$suffix';
      final nameB = 'tier2-b-$suffix';
      inputs.add(DuplicateCandidateInput(id: nameA, displayName: 'RecallPair${suffix}Alpha'));
      inputs.add(DuplicateCandidateInput(id: nameB, displayName: 'RecallPair${suffix}Alphb'));
      expectedTier2.add('$nameA/$nameB');
    }

    final result = await engine.analyze(inputs);
    final tier1Pairs = result.candidates
        .where((candidate) => candidate.tier == DuplicateTier.tier1ExactPhone)
        .map((candidate) => '${candidate.firstEntityId}/${candidate.secondEntityId}')
        .toSet();
    final tier2Pairs = result.candidates
        .where((candidate) => candidate.tier == DuplicateTier.tier2NameReview)
        .map((candidate) => '${candidate.firstEntityId}/${candidate.secondEntityId}')
        .toSet();
    final tier1Recall = tier1Pairs.intersection(expectedTier1).length;
    final tier2Recall = tier2Pairs.intersection(expectedTier2).length;
    expect(tier1Recall, expectedTier1.length);
    expect(tier2Recall, expectedTier2.length);
    // ignore: avoid_print
    print('DUPLICATE_RECALL tier1=$tier1Recall/${expectedTier1.length} tier2=$tier2Recall/${expectedTier2.length}');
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

  test('skewed deterministic scale reports bounded comparisons and median ratio', () async {
    const engine = DuplicateIntelligenceEngine();
    Future<(int, int, int)> measure(int length) async {
      final denseCount = (length * 7) ~/ 10;
      final input = List<DuplicateCandidateInput>.generate(
        length,
        (index) => DuplicateCandidateInput(
          id: 'skew-entity-$index',
          displayName: index < denseCount
              ? 'Synthetic Common Household'
              : 'SyntheticDistinct${index.toString().padLeft(5, '0')}',
          normalizedPhones: <String>['+96777${index.toString().padLeft(7, '0')}'],
        ),
        growable: false,
      );
      const syntax = PhoneIntelligenceEngine();
      expect(input.every((item) => syntax.classify(item.normalizedPhones.single).syntaxClass ==
          PhoneSyntaxClass.plausibleLocal), isTrue);
      final durations = <int>[];
      var comparisons = 0;
      var skippedBucketCount = 0;
      for (var repetition = 0; repetition < 3; repetition++) {
        final stopwatch = Stopwatch()..start();
        final result = await engine.analyze(input);
        stopwatch.stop();
        durations.add(stopwatch.elapsedMilliseconds);
        comparisons = result.fineGrainedComparisons;
        skippedBucketCount = result.skippedBucketCount;
        expect(result.candidates.any((pair) => pair.reasonCode == 'near_phone_review_only'), isTrue);
        expect(comparisons, lessThanOrEqualTo(40 * length));
        expect(skippedBucketCount, greaterThan(0));
      }
      durations.sort();
      return (comparisons, skippedBucketCount, durations[1]);
    }

    final fiveThousand = await measure(5000);
    final tenThousand = await measure(10000);
    // ignore: avoid_print
    print(
      'DUPLICATE_SKEW_SCALE N=5000 comparisons=${fiveThousand.$1} skippedBucketCount=${fiveThousand.$2} median_ms=${fiveThousand.$3} N=10000 comparisons=${tenThousand.$1} skippedBucketCount=${tenThousand.$2} median_ms=${tenThousand.$3}',
    );
    if (fiveThousand.$3 >= 50 && tenThousand.$3 >= 50) {
      expect(tenThousand.$3 / fiveThousand.$3, lessThan(3.0));
    }
  });
}
