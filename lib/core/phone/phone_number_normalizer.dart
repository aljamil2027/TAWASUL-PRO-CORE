/// E.164-aware phone normalization without changing the value shown to a user.
///
/// The app deliberately stores both the raw number and this normalized key so
/// that a user can preserve local formatting while searches and ownership
/// checks use one stable representation.
String normalizePhoneNumber(
  String raw, {
  String defaultCountryCode = '+967',
}) {
  final defaultCode = _countryCode(defaultCountryCode);
  if (defaultCode.isEmpty) {
    throw ArgumentError.value(
      defaultCountryCode,
      'defaultCountryCode',
      'A country code must contain digits.',
    );
  }

  var value = _westernDigits(raw).trim();
  if (value.isEmpty) {
    return '';
  }

  value = value.replaceAll(RegExp(r'[^0-9+]'), '');
  if (value.isEmpty) {
    return '';
  }

  if (value.startsWith('00')) {
    value = '+${value.substring(2)}';
  } else if (!value.startsWith('+')) {
    var localDigits = value.replaceAll('+', '');
    if (localDigits.startsWith('0')) {
      localDigits = localDigits.substring(1);
    }
    value = '$defaultCode$localDigits';
  }

  final digits = value.substring(1).replaceAll(RegExp(r'[^0-9]'), '');
  return digits.isEmpty ? '' : '+$digits';
}

String phoneDigitsForWhatsApp(String normalizedE164) {
  return normalizedE164.replaceAll(RegExp(r'[^0-9]'), '');
}

String _countryCode(String raw) {
  final digits = _westernDigits(raw).replaceAll(RegExp(r'[^0-9]'), '');
  return digits.isEmpty ? '' : '+$digits';
}

String _westernDigits(String value) {
  const digits = <String, String>{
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
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    final character = String.fromCharCode(rune);
    buffer.write(digits[character] ?? character);
  }
  return buffer.toString();
}
