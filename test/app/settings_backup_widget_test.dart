import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/app/settings_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';

void main() {
  testWidgets('backup creation shows Arabic passphrase validation', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [defaultCountryCodeProvider.overrideWith((ref) async => '+967')],
        child: MaterialApp(
          home: SettingsPage(
            encryptedHeader: true,
            onLanguageChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('النسخ الاحتياطي المشفر والاستعادة'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('النسخ الاحتياطي المشفر والاستعادة'), findsOneWidget);
    await tester.tap(find.text('إنشاء نسخة احتياطية مشفرة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إنشاء'));
    await tester.pumpAndSettle();
    expect(find.text('يجب أن تتكون كلمة المرور من ثمانية أحرف على الأقل.'), findsOneWidget);
    final fields = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    await tester.enterText(fields.at(0), 'abcdefgh');
    await tester.enterText(fields.at(1), 'abcdefgi');
    await tester.tap(find.text('إنشاء'));
    await tester.pumpAndSettle();
    expect(find.text('كلمتا المرور غير متطابقتين.'), findsOneWidget);
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_settings_creation_ui');
  });
}
