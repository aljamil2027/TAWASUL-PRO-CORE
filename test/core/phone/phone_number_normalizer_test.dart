import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/phone/phone_number_normalizer.dart';

void main() {
  test('normalizes Yemen local numbers with the configured default code', () {
    expect(
      normalizePhoneNumber('٧٧٧ ١٢٣ ٤٥٦'),
      '+967777123456',
    );
    expect(normalizePhoneNumber('0777 123 456'), '+967777123456');
    expect(normalizePhoneNumber('00967 777 123 456'), '+967777123456');
    expect(normalizePhoneNumber('+967 777 123 456'), '+967777123456');
  });

  test('supports a custom default country code and WhatsApp digits', () {
    expect(normalizePhoneNumber('05551234', defaultCountryCode: '+966'), '+9665551234');
    expect(phoneDigitsForWhatsApp('+967 777 123 456'), '967777123456');
  });
}
