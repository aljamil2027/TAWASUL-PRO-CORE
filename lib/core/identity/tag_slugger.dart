import '../text/arabic_text_normalizer.dart';

/// Generates a deterministic, ASCII-only tag slug, adding a stable suffix and
/// then a numeric disambiguator when the suffix is already in use.
class TagSlugger {
  const TagSlugger._();

  static String create(String name, Set<String> occupied) {
    final normalized = ArabicTextNormalizer.normalizeForComparison(name);
    final prefix = normalized
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final safePrefix = prefix.isEmpty ? 'tag' : prefix.substring(0, prefix.length > 24 ? 24 : prefix.length);
    final hash = _hash(normalized).toRadixString(16).padLeft(8, '0');
    final base = '$safePrefix-$hash';
    if (!occupied.contains(base)) return base;
    var suffix = 2;
    while (occupied.contains('$base-$suffix')) {
      suffix++;
    }
    return '$base-$suffix';
  }

  static int _hash(String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash;
  }
}
