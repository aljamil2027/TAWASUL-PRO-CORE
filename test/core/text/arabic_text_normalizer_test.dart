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
}
