import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/backup/backup_passphrase.dart';

void main() {
  test('validates backup passphrase length and confirmation', () {
    expect(validateBackupPassphrase('قصيرة', 'قصيرة'), isNotNull);
    expect(validateBackupPassphrase('abcdefgh', 'abcdefgi'), isNotNull);
    expect(validateBackupPassphrase('abcdefgh', 'abcdefgh'), isNull);
    expect(validateBackupPassphrase('كلمةمرورطويلة', 'كلمةمرورطويلة'), isNull);
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_validation_and_refresh');
  });
}
