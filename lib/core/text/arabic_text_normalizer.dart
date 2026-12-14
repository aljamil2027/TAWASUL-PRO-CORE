/// Pure-Dart normalization used for search keys and FTS/fallback indexes.
///
/// This intentionally does not change the display value stored for a user. It
/// only creates a stable comparison key.
class ArabicTextNormalizer {
  const ArabicTextNormalizer._();

  static const Map<String, String> _characterMap = <String, String>{
    'أ': 'ا',
    'إ': 'ا',
    'آ': 'ا',
    'ٱ': 'ا',
    'ؤ': 'و',
    'ئ': 'ي',
    'ة': 'ه',
    'ى': 'ي',
  };

  static const Map<String, String> _comparisonCharacterMap = <String, String>{
    'أ': 'ا',
    'إ': 'ا',
    'آ': 'ا',
    'ٱ': 'ا',
    'ى': 'ي',
    'ة': 'ه',
  };

  static const Map<String, String> _digitMap = <String, String>{
    '٠': '0',
    '١': '1',
    '٢': '2',
    '٣': '3',
    '٤': '4',
    '٥': '5',
    '٦': '6',
    '٧': '7',
    '٨': '8',
    '٩': '9',
    '۰': '0',
    '۱': '1',
    '۲': '2',
    '۳': '3',
    '۴': '4',
    '۵': '5',
    '۶': '6',
    '۷': '7',
    '۸': '8',
    '۹': '9',
  };

  /// Comparison-only key for duplicate detection. The legacy [normalize]
  /// method intentionally remains unchanged because it feeds the existing
  /// FTS5/search index for imported records.
  static String normalizeForComparison(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final character = String.fromCharCode(rune);
      final mappedDigit = _digitMap[character];
      if (mappedDigit != null) {
        buffer.write(mappedDigit);
      } else {
        buffer.write(_comparisonCharacterMap[character] ?? character);
      }
    }
    return buffer
        .toString()
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
        .replaceAll('ـ', '')
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Removes only a standalone leading honorific after comparison
  /// normalization. A prefix embedded in a name (for example محمد) is never
  /// removed.
  static String stripLeadingHonorifics(String normalizedValue) {
    const honorifics = <String>{
      'ا.',
      'د.',
      'م.',
      'الحاج',
      'الحاجه',
      'الشيخ',
      'الدكتور',
      'الدكتوره',
      'المهندس',
      'المهندسه',
      'الاستاذ',
      'الاستاذه',
    };
    final normalized = normalizeForComparison(normalizedValue);
    final separator = normalized.indexOf(' ');
    if (separator < 0) {
      return normalized;
    }
    final firstToken = normalized.substring(0, separator);
    if (!honorifics.contains(firstToken)) {
      return normalized;
    }
    return normalized.substring(separator + 1).trimLeft();
  }

  static String normalize(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final character = String.fromCharCode(rune);
      final mappedDigit = _digitMap[character];
      if (mappedDigit != null) {
        buffer.write(mappedDigit);
      } else {
        buffer.write(_characterMap[character] ?? character);
      }
    }

    return buffer
        .toString()
        // Arabic harakat and Quranic marks.
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
        // Tatweel/kashida.
        .replaceAll('ـ', '')
        // Keep search keys deterministic across pasted/newline input.
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
