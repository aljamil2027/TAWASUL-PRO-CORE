/// Deterministic, dependency-free phone syntax classification.
///
/// This class never changes a saved raw number. Yemen routing values below are
/// documented owner-verified baselines, not assertions about current carriers.
enum PhoneSyntaxClass {
  ussdServiceCode,
  plausibleLocal,
  plausibleInternational,
  incomplete,
  invalidUnverifiable,
}

class PhoneIntelligenceResult {
  final PhoneSyntaxClass syntaxClass;
  final Set<String> hints;
  final String sanitized;
  final String nationalDigits;

  const PhoneIntelligenceResult({
    required this.syntaxClass,
    required this.hints,
    required this.sanitized,
    required this.nationalDigits,
  });

  bool get plausible => syntaxClass == PhoneSyntaxClass.plausibleLocal ||
      syntaxClass == PhoneSyntaxClass.plausibleInternational;

  bool get unrecognizedPrefix => hints.contains('unrecognizedPrefix');
}

/// Layer 2 is independently derived and may coexist with any syntax class.
enum PhoneRelationFlag { duplicateSameEntity, sharedAcrossEntities }

enum PhoneLifecycleStatus { active, archived, blocked, unlinked, needsReview }

class PhoneIntelligenceEngine {
  const PhoneIntelligenceEngine({this.defaultCountryCode = '+967'});

  /// Owner-verified baseline for local mobile prefixes; these values must not
  /// be used to claim a current carrier identity.
  static const Set<String> ownerVerifiedYemenMobilePrefixes = <String>{
    '70',
    '71',
    '73',
    '77',
    '78',
  };

  /// Owner-verified baseline: national mobile length is 9 digits, beginning 7.
  static const int yemenMobileNationalLength = 9;

  /// Owner-verified baseline: landline area codes 1–7, seven digits total.
  static const Map<String, String> ownerVerifiedYemenLandlineAreas = <String, String>{
    '1': "Sana'a",
    '2': 'Aden',
    '3': 'Hodeidah / Raymah',
    '4': 'Taiz / Ibb',
    '5': 'Hadramaut / Shabwa / Mahrah',
    '6': 'Dhamar / Bayda / Marib / Jawf',
    '7': 'Amran / Hajjah / Saada / Mahwit',
  };
  static const Set<String> ownerVerifiedYemenLandlineAreaDigits =
      <String>{'1', '2', '3', '4', '5', '6', '7'};
  static const int yemenLandlineNationalLength = 7;

  final String defaultCountryCode;

  PhoneIntelligenceResult classify(String rawNumber, {bool ussdOverridden = false}) {
    final sanitized = _sanitize(rawNumber);
    final hints = <String>{};
    final originalDigits = _digitsOnly(sanitized);
    if (RegExp(r'^05\d{8}$').hasMatch(originalDigits)) {
      hints.add('possibleForeignLocal');
    }

    if (ussdOverridden || _isSymbolUssd(sanitized)) {
      return PhoneIntelligenceResult(
        syntaxClass: PhoneSyntaxClass.ussdServiceCode,
        hints: Set<String>.unmodifiable(hints),
        sanitized: sanitized,
        nationalDigits: originalDigits,
      );
    }

    if (!RegExp(r'^\+?\d+$').hasMatch(sanitized)) {
      return PhoneIntelligenceResult(
        syntaxClass: PhoneSyntaxClass.invalidUnverifiable,
        hints: Set<String>.unmodifiable(hints),
        sanitized: sanitized,
        nationalDigits: originalDigits,
      );
    }

    var value = sanitized;
    if (value.startsWith('00')) {
      value = '+${value.substring(2)}';
    }
    final hasPlus = value.startsWith('+');

    final defaultCode = defaultCountryCode.startsWith('+')
        ? defaultCountryCode.substring(1)
        : defaultCountryCode;
    if (hasPlus) {
      final internationalDigits = _digitsOnly(value.substring(1));
      if (internationalDigits.startsWith(defaultCode) &&
          internationalDigits.length > defaultCode.length) {
        value = internationalDigits.substring(defaultCode.length);
      } else {
        final valid = internationalDigits.length >= 8 &&
            internationalDigits.length <= 15 &&
            !internationalDigits.startsWith('0') &&
            !_isRepeatedFake(internationalDigits);
        return PhoneIntelligenceResult(
          syntaxClass: valid
              ? PhoneSyntaxClass.plausibleInternational
              : PhoneSyntaxClass.invalidUnverifiable,
          hints: Set<String>.unmodifiable(hints),
          sanitized: sanitized,
          nationalDigits: internationalDigits,
        );
      }
    } else if (value.startsWith(defaultCode) &&
        value.length > defaultCode.length &&
        value.length >= 11) {
      value = value.substring(defaultCode.length);
    }

    var national = _digitsOnly(value);
    if (national.startsWith('0')) {
      national = national.substring(1); // exactly one national trunk prefix
    }

    // Numeric short service codes are deliberately limited to 3–5 digits;
    // 1–2 digits are unclassifiable and 6+ digits use the table below.
    if (RegExp(r'^\d{3,5}$').hasMatch(national)) {
      return PhoneIntelligenceResult(
        syntaxClass: PhoneSyntaxClass.ussdServiceCode,
        hints: Set<String>.unmodifiable(hints),
        sanitized: sanitized,
        nationalDigits: national,
      );
    }

    final length = national.length;
    var syntaxClass = PhoneSyntaxClass.invalidUnverifiable;
    if (length >= 1 && length <= 2) {
      syntaxClass = PhoneSyntaxClass.invalidUnverifiable;
    } else if (length == yemenMobileNationalLength && national.startsWith('7')) {
      syntaxClass = PhoneSyntaxClass.plausibleLocal;
      if (!ownerVerifiedYemenMobilePrefixes.contains(national.substring(0, 2))) {
        hints.add('unrecognizedPrefix');
      }
    } else if (length == yemenLandlineNationalLength &&
        ownerVerifiedYemenLandlineAreaDigits.contains(national.substring(0, 1))) {
      syntaxClass = PhoneSyntaxClass.plausibleLocal;
      if (ownerVerifiedYemenMobilePrefixes.contains(national.substring(0, 2))) {
        hints.add('possibleTruncatedMobile');
      }
    } else if (length == 8 && RegExp(r'^[1-6]').hasMatch(national)) {
      syntaxClass = PhoneSyntaxClass.plausibleLocal;
      hints.add('unusualLength');
    } else if (length == 8 && national.startsWith('7') || length == 6) {
      syntaxClass = PhoneSyntaxClass.incomplete;
    }

    return PhoneIntelligenceResult(
      syntaxClass: syntaxClass,
      hints: Set<String>.unmodifiable(hints),
      sanitized: sanitized,
      nationalDigits: national,
    );
  }

  static String _sanitize(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      if ((rune >= 0x200e && rune <= 0x200f) ||
          (rune >= 0x202a && rune <= 0x202e)) {
        continue;
      }
      buffer.writeCharCode(rune);
    }
    return buffer
        .toString()
        .replaceAll(RegExp(r'[\s().\-\u00a0]'), '')
        .replaceAllMapped(RegExp(r'[٠-٩۰-۹]'), (match) {
          const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
          const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
          final character = match[0]!;
          final arabicIndex = arabicDigits.indexOf(character);
          final index = arabicIndex >= 0 ? arabicIndex : persianDigits.indexOf(character);
          return index.toString();
        });
  }

  static String _digitsOnly(String value) => value.replaceAll(RegExp(r'\D'), '');

  static bool _isSymbolUssd(String value) {
    return RegExp(r'^\*\d+(?:\*\d+)*#$').hasMatch(value) ||
        RegExp(r'^#\d+(?:#\d+)*#?$').hasMatch(value);
  }

  static bool _isRepeatedFake(String digits) {
    return digits.length >= 8 && RegExp(r'^(\d)\1+$').hasMatch(digits);
  }
}
