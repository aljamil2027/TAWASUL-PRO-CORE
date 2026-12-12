import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/phone/phone_intelligence_engine.dart';

void main() {
  const engine = PhoneIntelligenceEngine();

  test('owner-verified Yemen national formats are classified locally', () {
    for (final prefix in PhoneIntelligenceEngine.ownerVerifiedYemenMobilePrefixes) {
      expect(engine.classify('${prefix}1234567').syntaxClass, PhoneSyntaxClass.plausibleLocal);
    }
    expect(engine.classify('771234567').syntaxClass, PhoneSyntaxClass.plausibleLocal);
    expect(engine.classify('0771234567').syntaxClass, PhoneSyntaxClass.plausibleLocal);
    expect(engine.classify('1234567').syntaxClass, PhoneSyntaxClass.plausibleLocal);
    expect(engine.classify('876543210').syntaxClass, PhoneSyntaxClass.invalidUnverifiable);
    expect(engine.classify('771234567').hints, isEmpty);
    expect(
      engine.classify('791234567').hints,
      contains('unrecognizedPrefix'),
    );
  });

  test('country-prefix variants resolve Yemen numbers without changing raw input', () {
    for (final input in <String>['00967771234567', '+967771234567', '967771234567']) {
      expect(engine.classify(input).syntaxClass, PhoneSyntaxClass.plausibleLocal);
    }
    expect(engine.classify('00967771234567').sanitized, '00967771234567');
  });

  test('sanitizes Arabic digits, separators, and bidi controls', () {
    final result = engine.classify('\u200f٠٧٧-١٢٣٤٥٦٧');
    expect(result.syntaxClass, PhoneSyntaxClass.plausibleLocal);
    expect(result.sanitized, '0771234567');
  });

  test('USSD boundaries are exact and overridable', () {
    expect(engine.classify('12').syntaxClass, PhoneSyntaxClass.invalidUnverifiable);
    expect(engine.classify('123').syntaxClass, PhoneSyntaxClass.ussdServiceCode);
    expect(engine.classify('12345').syntaxClass, PhoneSyntaxClass.ussdServiceCode);
    expect(engine.classify('123456').syntaxClass, PhoneSyntaxClass.incomplete);
    expect(engine.classify('*123#').syntaxClass, PhoneSyntaxClass.ussdServiceCode);
    expect(engine.classify('123456', ussdOverridden: true).syntaxClass, PhoneSyntaxClass.ussdServiceCode);
  });

  test('D1b totality: every synthetic national input length 1 through 15 has one class', () {
    final cases = <(String, PhoneSyntaxClass)>[
      ('1', PhoneSyntaxClass.invalidUnverifiable),
      ('12', PhoneSyntaxClass.invalidUnverifiable),
      ('123', PhoneSyntaxClass.ussdServiceCode),
      ('1234', PhoneSyntaxClass.ussdServiceCode),
      ('12345', PhoneSyntaxClass.ussdServiceCode),
      ('123456', PhoneSyntaxClass.incomplete),
      ('1234567', PhoneSyntaxClass.plausibleLocal),
      ('12345678', PhoneSyntaxClass.plausibleLocal),
      ('791234567', PhoneSyntaxClass.plausibleLocal),
      ('0771234567', PhoneSyntaxClass.plausibleLocal),
      ('96777123456', PhoneSyntaxClass.incomplete),
      ('967771234567', PhoneSyntaxClass.plausibleLocal),
      ('9677712345678', PhoneSyntaxClass.invalidUnverifiable),
      ('96777123456789', PhoneSyntaxClass.invalidUnverifiable),
      ('967771234567890', PhoneSyntaxClass.invalidUnverifiable),
    ];
    for (final (syntheticInput, expected) in cases) {
      final result = engine.classify(syntheticInput);
      expect(syntheticInput.length, inInclusiveRange(1, 15));
      expect(PhoneSyntaxClass.values.where((value) => value == result.syntaxClass).length, 1);
      expect(result.syntaxClass, expected, reason: 'inputLength=${syntheticInput.length}');
    }
    expect(cases.map((item) => item.$1.length).toSet(), Set<int>.from(List<int>.generate(15, (i) => i + 1)));
    expect(engine.classify('7712345').hints, contains('possibleTruncatedMobile'));
    expect(engine.classify('12345678').hints, contains('unusualLength'));
    expect(engine.classify('0512345678').hints, contains('possibleForeignLocal'));
    expect(engine.classify('12345ABC').syntaxClass, PhoneSyntaxClass.invalidUnverifiable);
  });

  test('international syntax rejects leading zero and repeated fake numbers', () {
    expect(engine.classify('+12025550123').syntaxClass, PhoneSyntaxClass.plausibleInternational);
    expect(engine.classify('+012345678').syntaxClass, PhoneSyntaxClass.invalidUnverifiable);
    expect(engine.classify('+11111111').syntaxClass, PhoneSyntaxClass.invalidUnverifiable);
  });
}
