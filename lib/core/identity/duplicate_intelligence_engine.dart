import 'dart:isolate';

import '../phone/phone_intelligence_engine.dart';
import '../text/arabic_text_normalizer.dart';

/// Plain, isolate-sendable data only. Database handles/rows never cross the
/// isolate boundary.
class DuplicateCandidateInput {
  final String id;
  final String displayName;
  final List<String> normalizedPhones;
  final String email;
  final String organization;
  final String city;
  final bool needsFollowUp;

  const DuplicateCandidateInput({
    required this.id,
    required this.displayName,
    this.normalizedPhones = const <String>[],
    this.email = '',
    this.organization = '',
    this.city = '',
    this.needsFollowUp = false,
  });
}

enum DuplicateTier { tier1ExactPhone, tier2NameReview, tier3DataReview, tier4Incomplete }

class DuplicateIntelligenceCandidate {
  final String firstEntityId;
  final String secondEntityId;
  final DuplicateTier tier;
  final String reasonCode;

  const DuplicateIntelligenceCandidate({
    required this.firstEntityId,
    required this.secondEntityId,
    required this.tier,
    required this.reasonCode,
  });
}

class DuplicateIntelligenceResult {
  final List<DuplicateIntelligenceCandidate> candidates;
  final int skippedBucketCount;
  final int fineGrainedComparisons;
  final List<String> tier4EntityIds;

  const DuplicateIntelligenceResult({
    required this.candidates,
    required this.skippedBucketCount,
    required this.fineGrainedComparisons,
    required this.tier4EntityIds,
  });
}

class DuplicateIntelligenceEngine {
  const DuplicateIntelligenceEngine();

  static const int maximumBucketSize = 150;

  Future<DuplicateIntelligenceResult> analyze(List<DuplicateCandidateInput> input) {
    final immutableInput = List<DuplicateCandidateInput>.unmodifiable(
      input.map((item) => DuplicateCandidateInput(
        id: item.id,
        displayName: item.displayName,
        normalizedPhones: List<String>.unmodifiable(item.normalizedPhones),
        email: item.email,
        organization: item.organization,
        city: item.city,
        needsFollowUp: item.needsFollowUp,
      )),
    );
    return Isolate.run(() => _analyzeInIsolate(immutableInput));
  }

  static DuplicateIntelligenceResult _analyzeInIsolate(
    List<DuplicateCandidateInput> input,
  ) {
    final byId = <String, DuplicateCandidateInput>{for (final item in input) item.id: item};
    final names = <String, String>{};
    final phoneKeys = <String, Set<String>>{};
    final phoneTails = <String, Set<String>>{};
    final blocks = <String, Set<String>>{};
    final tier4Ids = <String>[];

    void addBlock(String key, String id) {
      if (key.isNotEmpty) blocks.putIfAbsent(key, () => <String>{}).add(id);
    }

    for (final item in input) {
      final normalized = ArabicTextNormalizer.stripLeadingHonorifics(
        ArabicTextNormalizer.normalizeForComparison(item.displayName),
      );
      names[item.id] = normalized;
      final tokens = normalized.split(' ').where((token) => token.isNotEmpty).toSet();
      final unavailable = item.needsFollowUp || normalized.isEmpty || item.normalizedPhones.isEmpty;
      if (unavailable) tier4Ids.add(item.id);

      addBlock('name:$normalized', item.id);
      for (final token in tokens) {
        addBlock('token:$token', item.id);
        addBlock('prefix:${token.substring(0, token.length < 3 ? token.length : 3)}', item.id);
      }
      for (final gram in _trigrams(normalized)) {
        addBlock('gram:$gram', item.id);
      }
      for (final phone in item.normalizedPhones.where((value) => const PhoneIntelligenceEngine().classify(value).plausible)) {
        addBlock('phone:$phone', item.id);
        phoneKeys.putIfAbsent(item.id, () => <String>{}).add(phone);
        final tails = phoneTails.putIfAbsent(item.id, () => <String>{});
        for (final width in <int>[7, 8]) {
          if (phone.length < width) continue;
          final tail = phone.substring(phone.length - width);
          tails.add(tail);
          addBlock('last$width:$tail', item.id);
          for (var index = 0; index < tail.length; index++) {
            addBlock('edit$width:${tail.replaceRange(index, index + 1, '')}', item.id);
          }
        }
      }
      final email = ArabicTextNormalizer.normalizeForComparison(item.email);
      if (email.isNotEmpty) addBlock('email:$email', item.id);
      final organization = ArabicTextNormalizer.normalizeForComparison(item.organization);
      final city = ArabicTextNormalizer.normalizeForComparison(item.city);
      if (organization.isNotEmpty || city.isNotEmpty) addBlock('org-city:$organization|$city', item.id);
    }

    final pairKeys = <String>{};
    final maximumComparisons = input.length * 40;
    var skipped = 0;
    final orderedBlocks = blocks.entries.toList(growable: false)
      ..sort((first, second) {
        final priority = _blockPriority(first.key).compareTo(_blockPriority(second.key));
        return priority == 0 ? first.key.compareTo(second.key) : priority;
      });
    String pairKey(String left, String right) =>
        left.compareTo(right) <= 0 ? '$left\u0000$right' : '$right\u0000$left';

    for (final entry in orderedBlocks) {
      if (pairKeys.length >= maximumComparisons) break;
      final bucket = entry.value;
      if (bucket.length < 2) continue;
      if (bucket.length > maximumBucketSize && !entry.key.startsWith('phone:')) {
        skipped++;
        continue;
      }
      final isExactBlock = entry.key.startsWith('name:') ||
          entry.key.startsWith('phone:') ||
          entry.key.startsWith('email:') ||
          entry.key.startsWith('org-city:');
      final ids = bucket.toList(growable: false)
        ..sort((firstId, secondId) {
          final byName = (names[firstId] ?? '').compareTo(names[secondId] ?? '');
          return byName == 0 ? firstId.compareTo(secondId) : byName;
        });
      // Exact-key groups need only a stable star to surface every member;
      // fuzzy blocks compare neighboring normalized names, avoiding all-pairs.
      for (var index = 0;
          index < ids.length - 1 && pairKeys.length < maximumComparisons;
          index++) {
        final first = isExactBlock ? ids.first : ids[index];
        pairKeys.add(pairKey(first, ids[index + 1]));
      }
    }

    final candidates = <DuplicateIntelligenceCandidate>[];
    for (final key in pairKeys) {
      final parts = key.split('\u0000');
      final firstId = parts[0];
      final secondId = parts[1];
      final first = byId[firstId]!;
      final second = byId[secondId]!;
      final firstPhones = phoneKeys[firstId] ?? const <String>{};
      final secondPhones = phoneKeys[secondId] ?? const <String>{};
      final sharedPhones = firstPhones.intersection(secondPhones);
      final nearPhone = (phoneTails[firstId] ?? const <String>{})
              .intersection(phoneTails[secondId] ?? const <String>{})
              .isNotEmpty ||
          _hasEditDistanceOne(firstPhones, secondPhones);
      final firstName = names[firstId] ?? '';
      final secondName = names[secondId] ?? '';
      final sameName = firstName.isNotEmpty && firstName == secondName;
      final similarName = _nameSimilarity(firstName, secondName);
      DuplicateTier? tier;
      var reason = '';

      final sameEmail = first.email.trim().isNotEmpty &&
          ArabicTextNormalizer.normalizeForComparison(first.email) ==
              ArabicTextNormalizer.normalizeForComparison(second.email);
      final sameOrganizationAndCity =
          (first.organization.isNotEmpty || first.city.isNotEmpty) &&
              ArabicTextNormalizer.normalizeForComparison(first.organization) ==
                  ArabicTextNormalizer.normalizeForComparison(second.organization) &&
              ArabicTextNormalizer.normalizeForComparison(first.city) ==
                  ArabicTextNormalizer.normalizeForComparison(second.city);
      if (sharedPhones.isNotEmpty) {
        tier = DuplicateTier.tier1ExactPhone;
        reason = sameName ? 'same_phone_same_name' : 'same_phone_different_name';
      } else if (nearPhone) {
        tier = DuplicateTier.tier3DataReview;
        reason = 'near_phone_review_only';
      } else if (sameName && firstPhones.isNotEmpty && secondPhones.isNotEmpty) {
        tier = DuplicateTier.tier3DataReview;
        reason = 'same_name_different_phone';
      } else if (sameName || similarName >= 0.20) {
        tier = DuplicateTier.tier2NameReview;
        reason = 'similar_arabic_name';
      } else if (sameEmail || sameOrganizationAndCity) {
        tier = DuplicateTier.tier3DataReview;
        reason = 'matching_contact_data';
      } else if (first.needsFollowUp || second.needsFollowUp) {
        tier = DuplicateTier.tier4Incomplete;
        reason = 'needs_follow_up';
      }
      if (tier != null) {
        candidates.add(DuplicateIntelligenceCandidate(
          firstEntityId: firstId,
          secondEntityId: secondId,
          tier: tier,
          reasonCode: reason,
        ));
      }
    }

    return DuplicateIntelligenceResult(
      candidates: List<DuplicateIntelligenceCandidate>.unmodifiable(candidates),
      skippedBucketCount: skipped,
      fineGrainedComparisons: pairKeys.length,
      tier4EntityIds: List<String>.unmodifiable(tier4Ids),
    );
  }

  static int _blockPriority(String key) {
    if (key.startsWith('name:')) return 0;
    if (key.startsWith('phone:') || key.startsWith('email:') || key.startsWith('org-city:')) return 1;
    if (key.startsWith('gram:')) return 2;
    if (key.startsWith('token:')) return 3;
    if (key.startsWith('prefix:')) return 4;
    return 5;
  }

  static bool _hasEditDistanceOne(Set<String> first, Set<String> second) {
    for (final left in first) {
      for (final right in second) {
        if (_editDistanceAtMostOne(left, right)) return true;
      }
    }
    return false;
  }

  static bool _editDistanceAtMostOne(String first, String second) {
    if ((first.length - second.length).abs() > 1 || first == second) return false;
    var firstIndex = 0;
    var secondIndex = 0;
    var edits = 0;
    while (firstIndex < first.length && secondIndex < second.length) {
      if (first[firstIndex] == second[secondIndex]) {
        firstIndex++;
        secondIndex++;
        continue;
      }
      edits++;
      if (edits > 1) return false;
      if (first.length > second.length) {
        firstIndex++;
      } else if (second.length > first.length) {
        secondIndex++;
      } else {
        firstIndex++;
        secondIndex++;
      }
    }
    if (firstIndex < first.length || secondIndex < second.length) edits++;
    return edits == 1;
  }

  static Set<String> _trigrams(String value) {
    final compact = value.replaceAll(' ', '');
    if (compact.length < 3) return <String>{compact};
    return <String>{
      for (var index = 0; index <= compact.length - 3; index++)
        compact.substring(index, index + 3),
    };
  }

  static double _nameSimilarity(String first, String second) {
    if (first.isEmpty || second.isEmpty) return 0;
    if (first == second) return 1;
    final firstTokens = first.split(' ').where((token) => token.isNotEmpty).toSet();
    final secondTokens = second.split(' ').where((token) => token.isNotEmpty).toSet();
    final union = firstTokens.union(secondTokens);
    if (union.isEmpty) return 0;
    final overlap = firstTokens.intersection(secondTokens).length / union.length;
    final firstGrams = _trigrams(first);
    final secondGrams = _trigrams(second);
    final gramUnion = firstGrams.union(secondGrams);
    final dice = gramUnion.isEmpty ? 0 : firstGrams.intersection(secondGrams).length / gramUnion.length;
    return overlap * 0.6 + dice * 0.4;
  }
}
