import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tawasul_pro/core/storage/encrypted_database.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('opens SQLCipher, persists a record, and hides the SQLite header',
      (tester) async {
    final database = EncryptedDatabase();
    final path = await database.open();

    await database.writeProbe(value: 'android-sprint-0');
    expect(await database.readProbe(), 'android-sprint-0');
    expect(await database.hasEncryptedFileHeader(), isTrue);
    expect(await File(path).exists(), isTrue);

    await database.close();
    final reopened = EncryptedDatabase();
    await reopened.open();
    expect(await reopened.readProbe(), 'android-sprint-0');
    expect(await reopened.hasEncryptedFileHeader(), isTrue);
    await reopened.close();
  });
}
