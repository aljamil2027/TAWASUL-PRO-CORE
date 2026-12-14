import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/app/events_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/ui/app_copy.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/contacts_page.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/import/presentation/import_page.dart';

void main() {
  test('fixed zone, midnight rollover and Arabic rule copy', () {
    expect(localArabicTime('2026-12-13T20:23:00Z', fixedOffset: const Duration(hours: 3)), '13 ديسمبر 2026 • 11:23 م');
    expect(localArabicTime('2026-12-13T21:00:00Z', fixedOffset: const Duration(hours: 3)), '14 ديسمبر 2026 • 12:00 ص');
    expect(eventCopy(const TimelineEventRecord(
      id: '1', entityId: '1', eventType: 'import_summary', title: 'استيراد',
      description: 'import:00000000-0000-0000-0000-000000000000 rows:4333',
      occurredAtUtc: '', recordedAtUtc: '', source: 'import', relatedEntityId: null, isVerified: true,
    )), 'تم استيراد 4,333 صفاً');
    expect(['display_name','contains','phone_syntax_class','equals','ussdServiceCode'].map(arabicKey),
        ['الاسم','يحتوي على','تصنيف الرقم','يساوي','كود خدمة']);
  });
  testWidgets('Arabic screens never expose wire values', (tester) async {
    Future<void> scan(Widget page, String expected) async {
      await tester.pumpWidget(ProviderScope(overrides: [
        contactsProvider('').overrideWith((ref) async => const [Contact(id: '1', displayName: 'اختبار')]),
        timelineEventsProvider.overrideWith((ref) async => const [TimelineEventRecord(
          id: '1', entityId: '1', eventType: 'trust_changed', title: 'الثقة', description: 'unknown → needs_follow_up',
          occurredAtUtc: '2026-01-01T12:00:00Z', recordedAtUtc: '', source: 'app', relatedEntityId: null, isVerified: true,
        )]),
        importJobsProvider.overrideWith((ref) async => const [ImportJobRecord(id: '1', sourceType: ImportSourceType.vcf,
          sourceLabel: 'fixture.vcf', status: ImportJobStatus.committed, totalRows: 1, insertedCount: 1, mergedCount: 0,
          skippedCount: 0, createdAtUtc: '', committedAtUtc: null, rolledBackAtUtc: null)]),
      ], child: MaterialApp(locale: const Locale('ar'), supportedLocales: const [Locale('ar')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates, home: page)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 200));
      // ignore: avoid_print
      print('PR7_TRACE rendered ${page.runtimeType}');
      expect(find.textContaining(expected), findsWidgets);
      if (page is ContactsPage) expect(find.textContaining('غير متأكد منه'), findsNothing);
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        expect(text.data ?? text.textSpan?.toPlainText() ?? '', isNot(matches(RegExp('personal|committed|display_name|phone_syntax_class|unknown|needs_follow_up'))));
      }
      expect(tester.takeException(), isNull);
    }
    await scan(const ContactsPage(), 'اختبار');
    await scan(const EventsPage(), 'يحتاج متابعة');
    await scan(Scaffold(body: ImportHistorySection(onRollback: (_) async {}, busy: false)), 'معتمد');
    // ignore: avoid_print
    print('PR7_TEST_PASS arabic');
  });
}
