import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/app/settings_backup_section.dart';
import 'package:tawasul_pro/app/settings_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/backup/backup_coordinator.dart';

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

  testWidgets('stages restore, reports bad passphrase, exits and cancels', (tester) async {
    var pending = false;
    var exited = false;
    final actions = BackupRestoreActions(
      pickFile: () async => File('selected.sqlite'),
      stage: (file, passphrase) async {
        if (passphrase != 'correct-passphrase') {
          throw const BackupOperationException('كلمة المرور غير صحيحة أو الملف تالف.');
        }
        pending = true;
      },
      hasPending: () async => pending,
      cancel: () async { pending = false; },
      exitApp: () async { exited = true; },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [defaultCountryCodeProvider.overrideWith((ref) async => '+967')],
        child: MaterialApp(home: SettingsPage(
          encryptedHeader: true,
          onLanguageChanged: (_) {},
          restoreActions: actions,
        )),
      ),
    );
    await tester.pumpAndSettle();
    final restoreButton = find.text('استعادة من نسخة مشفرة');
    await tester.scrollUntilVisible(restoreButton, 200, scrollable: find.byType(Scrollable).first);

    Future<void> attempt(String passphrase) async {
      await tester.ensureVisible(restoreButton);
      await tester.tap(restoreButton);
      await tester.pumpAndSettle();
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), passphrase);
      await tester.tap(find.text('متابعة'));
      await tester.pumpAndSettle();
      expect(find.text('سيتم استبدال البيانات الحالية بهذه النسخة الاحتياطية عند إعادة تشغيل التطبيق. هل تريد المتابعة؟'), findsOneWidget);
      await tester.tap(find.text('تأكيد'));
      await tester.pumpAndSettle();
    }

    await attempt('wrong-passphrase');
    expect(find.text('كلمة المرور غير صحيحة أو الملف تالف.'), findsOneWidget);
    expect(pending, isFalse);
    ScaffoldMessenger.of(tester.element(restoreButton)).hideCurrentSnackBar();
    await tester.pumpAndSettle();
    await attempt('correct-passphrase');
    final notice = find.text('تم تجهيز النسخة الاحتياطية للاستعادة بنجاح. أعد تشغيل التطبيق لإتمام الاستعادة.');
    await tester.ensureVisible(notice);
    expect(notice, findsOneWidget);
    final exit = find.text('إغلاق التطبيق لإتمام الاستعادة');
    await tester.ensureVisible(exit);
    await tester.pumpAndSettle();
    await tester.tap(exit);
    await tester.pump();
    expect(exited, isTrue);
    final cancel = find.text('إلغاء الاستعادة المعلّقة');
    await tester.ensureVisible(cancel);
    await tester.pumpAndSettle();
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(pending, isFalse);
    expect(notice, findsNothing);
    expect(find.text('تم إلغاء الاستعادة المعلّقة.'), findsOneWidget);
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_settings_restore_ui');
  });

  testWidgets('shows an existing pending restore on load', (tester) async {
    final actions = BackupRestoreActions(
      pickFile: () async => null,
      stage: (_, _) async {},
      hasPending: () async => true,
      cancel: () async {},
      exitApp: () async {},
    );
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      home: Scaffold(body: SettingsBackupSection(restoreActions: actions)),
    )));
    await tester.pumpAndSettle();
    expect(find.text('تم تجهيز النسخة الاحتياطية للاستعادة بنجاح. أعد تشغيل التطبيق لإتمام الاستعادة.'), findsOneWidget);
  });

}
