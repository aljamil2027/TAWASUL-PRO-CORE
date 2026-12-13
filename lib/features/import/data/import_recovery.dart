import 'dart:convert';

import '../../../core/text/arabic_text_normalizer.dart';
import '../domain/import_models.dart';

// Two independent 64-bit accumulators. This is an identity fingerprint inside
// the encrypted store, not an authentication token or an anonymization scheme.
String sourceFingerprint(ImportContactRow row) {
  final fields = jsonEncode([
    row.displayName.trim(), row.givenName.trim(), row.familyName.trim(),
    row.organization.trim(),
    row.emails.map((e) => e.trim().toLowerCase()).toList()..sort(),
    row.phones.map((p) => p.rawNumber.trim()).toList()..sort(),
  ]);
  var a = 0xcbf29ce484222325;
  var b = 5381;
  for (final unit in fields.codeUnits) {
    a = (a ^ unit) * 0x100000001b3;
    b = (b * 33) ^ unit;
  }
  return '${a.toRadixString(16)}:${b.toRadixString(16)}';
}

class SourceOccurrences {
  final _counts = <String, int>{};

  String next(ImportContactRow row) {
    final key = sourceFingerprint(row);
    final index = _counts.update(key, (n) => n + 1, ifAbsent: () => 1);
    return '$key:$index';
  }
}

/// Convert the parser's conservative suggestions to the actual commit plan.
/// Never infer a link from the name alone. A duplicate with a different name
/// remains independently editable, but one-tap commit journals it by default.
ImportAnalysis planRecovery(ImportAnalysis analysis, List<ExistingEntityForDuplicate> existing,
    Map<String, String> represented) {
  final byId = {for (final entity in existing) entity.id: entity};
  final occurrences = SourceOccurrences();
  ImportCandidate plan(ImportCandidate candidate) {
    final row = candidate.row;
    final key = occurrences.next(row);
    final phones = row.phones.where((p) => p.isUsable).map((p) => p.normalizedE164).toSet();
    final name = ArabicTextNormalizer.normalizeForComparison(row.displayName);
    String? target = represented[key];
    for (final match in candidate.matches) {
      final other = byId[match.existingEntityId];
      if (other == null || phones.isEmpty || match.reason != DuplicateMatchReason.exactE164) continue;
      final otherPhones = other.normalizedPhones.toSet();
      if (otherPhones.length == phones.length && otherPhones.containsAll(phones) &&
          name == ArabicTextNormalizer.normalizeForComparison(other.displayName)) {
        target = other.id;
        break;
      }
    }
    if (target != null) return candidate.copyWith(decision: ImportDecision.skip, representedBy: target);
    return switch (candidate.classification) {
      ImportClassification.noPhone || ImportClassification.incompletePhone =>
        candidate.copyWith(decision: ImportDecision.createNew),
      ImportClassification.exactPhone || ImportClassification.serviceCode => candidate.copyWith(decision: ImportDecision.skip),
      _ => candidate,
    };
  }
  return ImportAnalysis(sourceType: analysis.sourceType, sourceLabel: analysis.sourceLabel,
      candidates: analysis.candidates.map(plan).toList(), metrics: analysis.metrics,
      elapsedMilliseconds: analysis.elapsedMilliseconds);
}
