import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';

void main() {
  test('only plausible contact numbers get a prefix', () {
    for (final raw in ['8664065154', '77100000', '*100#']) {
      final item = WorkshopContact.fromRow({'raw_number': raw, 'normalized_e164': '+967777123456'});
      expect(item.operatorPrefix, isEmpty);
      expect(item.primaryPhone, raw);
    }
    expect(operatorPrefixOf('+9678664065154'), isEmpty);
    expect(operatorPrefixOf('+967777123456'), '+96777');
    // ignore: avoid_print
    print('PR7_TEST_PASS prefix');
  });
}
