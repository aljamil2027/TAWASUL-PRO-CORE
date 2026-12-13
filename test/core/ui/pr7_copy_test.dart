import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/ui/app_copy.dart';

void main() {
  test('additional phone count agrees with the Arabic noun', () {
    expect([0, 1, 2, 3].map(moreNumbers), ['', 'رقم آخر', 'رقمان آخران', '٣ أرقام أخرى']);
    // ignore: avoid_print
    print('PR7_TEST_PASS quiet_lists');
  });
}
