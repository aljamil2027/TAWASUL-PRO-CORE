import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/app/dashboard_page.dart';
import 'package:tawasul_pro/app/settings_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/dashboard/dashboard_decision_counts.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/ui/ltr_text.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/contact_form_page.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('decision counts use only persisted, non-merged rows', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE entities (id TEXT, is_archived INTEGER, merged_into_entity_id TEXT)');
      await db.execute('CREATE TABLE entity_tags (entity_id TEXT)');
      await db.execute('CREATE TABLE entity_phones (entity_id TEXT, is_active INTEGER)');
      await db.execute('CREATE TABLE duplicate_candidates (status TEXT, entity_a_id TEXT, entity_b_id TEXT)');
      await db.execute('CREATE TABLE number_triage_items (status TEXT, service_choice TEXT, entity_id TEXT)');
      await db.execute("INSERT INTO entities VALUES ('a',0,NULL),('b',0,NULL),('merged',0,'a'),('archived',1,NULL)");
      await db.execute("INSERT INTO entity_tags VALUES ('a')");
      await db.execute("INSERT INTO entity_phones VALUES ('a',1),('b',0),('merged',1)");
      await db.execute("INSERT INTO duplicate_candidates VALUES ('pending','a','b'),('pending','merged','b'),('dismissed','a','b')");
      await db.execute("INSERT INTO number_triage_items VALUES ('pending','',NULL),('pending','', 'merged'),('pending','saved',NULL)");
      final counts = await readDashboardDecisionCounts(db);
      expect([counts.duplicates, counts.triage, counts.uncategorized, counts.noPhone], [1, 1, 1, 1]);
    } finally {
      await db.close();
    }
  });

  testWidgets('Home, collapsed details, Settings and filename geometry', (tester) async {
    await tester.pumpWidget(ProviderScope(key: UniqueKey(), overrides: [
      dashboardContactCountProvider.overrideWith((ref) async => 4280),
      dashboardRecentContactsProvider.overrideWith((ref) async => const <Contact>[]),
      dashboardDecisionCountsProvider.overrideWith((ref) async => const DashboardDecisionCounts(duplicates: 1, triage: 2, uncategorized: 3, noPhone: 4)),
    ], child: MaterialApp(locale: const Locale('ar'), supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate], home: DashboardPage(onOpenContacts: (_) {}, onOpenArchive: () {}))));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('يحتاج قرارك'), findsOneWidget);
    expect(find.text('تكرارات من الاستيراد'), findsOneWidget);
    expect(find.text('فحص التكرارات'), findsOneWidget);
    expect(find.text('بدون رقم'), findsOneWidget);
    expect(find.text('4280'), findsOneWidget);
    // ignore: avoid_print
    print('PR8_TRACE decision counts rendered');
    await tester.pumpWidget(ProviderScope(key: UniqueKey(), overrides: [
      tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
      lifeDomainsProvider.overrideWith((ref) async => const <LifeDomainRecord>[]),
    ], child: const MaterialApp(locale: Locale('ar'), supportedLocales: [Locale('ar')],
      localizationsDelegates: [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate], home: ContactFormPage())));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.scrollUntilVisible(find.text('إضافة تفاصيل'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('الاسم الكامل'), findsNothing);
    await tester.tap(find.text('إضافة تفاصيل'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('الاسم الكامل'), findsOneWidget);
    // ignore: avoid_print
    print('PR8_TRACE details expanded');
    await tester.pumpWidget(ProviderScope(key: UniqueKey(), overrides: [
      defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
    ], child: MaterialApp(locale: const Locale('ar'), supportedLocales: const [Locale('ar')],
      localizationsDelegates: [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: SettingsPage(encryptedHeader: true, onLanguageChanged: (_) {}))));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('قفل التطبيق'), findsNothing);
    await tester.pumpWidget(const MaterialApp(home: Directionality(textDirection: TextDirection.rtl,
      child: Scaffold(body: Center(child: LtrFilename('جهات الاتصال.vcf'))))));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<Row>(find.descendant(of: find.byType(LtrFilename), matching: find.byType(Row))).textDirection,
      TextDirection.ltr);
    expect(tester.getTopLeft(find.text('.vcf')).dx,
      greaterThan(tester.getTopLeft(find.text('جهات الاتصال')).dx));
    expect(tester.getTopLeft(find.text('.vcf')).dx,
      greaterThanOrEqualTo(tester.getTopRight(find.text('جهات الاتصال')).dx));
    expect(tester.takeException(), isNull);
    // ignore: avoid_print
    print('PR8_TEST_PASS screen_polish_and_carryover');
  });
}
