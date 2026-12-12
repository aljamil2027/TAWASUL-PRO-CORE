import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/text/arabic_text_normalizer.dart';

void main() {
  test('normalizes Arabic search variants and keeps words separated', () {
    expect(
      ArabicTextNormalizer.normalize('أَحْمَد ـ  مَكْتَبَة'),
      'احمد مكتبه',
    );
    expect(ArabicTextNormalizer.normalize('إيمان آمنة أمل'), 'ايمان امنه امل');
    expect(ArabicTextNormalizer.normalize('على ة ١٢٣ ۱۲۳'), 'علي ه 123 123');
  });

  test('comparison normalization applies Arabic and Latin comparison rules', () {
    expect(
      ArabicTextNormalizer.normalizeForComparison('أَحْمَدـ  ABC ١٢'),
      'احمد abc 12',
    );
    expect(
      ArabicTextNormalizer.stripLeadingHonorifics(
        ArabicTextNormalizer.normalizeForComparison('أ. أحمد'),
      ),
      'احمد',
    );
    expect(
      ArabicTextNormalizer.stripLeadingHonorifics(
        ArabicTextNormalizer.normalizeForComparison('الحاجة فاطمة'),
      ),
      'فاطمه',
    );
  });

  test('honorific stripping only removes standalone leading tokens', () {
    for (final name in <String>['محمد', 'مراد', 'اسامه']) {
      final normalized = ArabicTextNormalizer.normalizeForComparison(name);
      expect(ArabicTextNormalizer.stripLeadingHonorifics(normalized), normalized);
    }
    expect(
      ArabicTextNormalizer.stripLeadingHonorifics('د. محمد'),
      'محمد',
    );
  });

  test('comparison helpers do not mutate caller display values', () {
    const displayName = 'أ. أحمد';
    ArabicTextNormalizer.stripLeadingHonorifics(
      ArabicTextNormalizer.normalizeForComparison(displayName),
    );
    expect(displayName, 'أ. أحمد');
  });
}
