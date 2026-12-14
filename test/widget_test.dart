import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/app/settings_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/dashboard/dashboard_decision_counts.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/contact_detail_page.dart';
import 'package:tawasul_pro/features/contacts/presentation/contact_form_page.dart';
import 'package:tawasul_pro/features/contacts/presentation/contacts_page.dart';
import 'package:tawasul_pro/main.dart';

void main() {
  const snapshot = StartupSnapshot(
    databasePath: '/test/tawasul_pro.sqlite',
    encryptedHeader: true,
  );

  testWidgets(
    'full Arabic app renders the home shell without localization exceptions',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            startupProvider.overrideWith((ref) async => snapshot),
            defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
            contactsProvider('').overrideWith((ref) async => const []),
            dashboardDecisionCountsProvider.overrideWith((ref) async => const DashboardDecisionCounts(duplicates: 0, triage: 0, uncategorized: 0, noPhone: 0)),
            dashboardContactCountProvider.overrideWith((ref) async => 0),
            dashboardRecentContactsProvider.overrideWith((ref) async => const []),
            archivedContactsProvider.overrideWith((ref) async => const []),
            tagsProvider.overrideWith((ref) async => const []),
            lifeDomainsProvider.overrideWith((ref) async => const []),
            timelineEventsProvider.overrideWith((ref) async => const []),
          ],
          child: const TawasulApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(TawasulApp), findsOneWidget);
      expect(find.byType(AppShell), findsOneWidget);
      expect(find.text('التواصل الذكي'), findsOneWidget);
      expect(find.text('الرئيسية'), findsOneWidget);
    },
  );

  // There is no separate app-lock route in this release. This is the fail-closed
  // secure-store screen shown when the database key cannot be recovered.
  testWidgets(
    'full Arabic app renders the secure-store failure screen without localization exceptions',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            startupProvider.overrideWith((ref) async {
              throw StateError('database key unavailable in widget test');
            }),
            defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
            contactsProvider('').overrideWith((ref) async => const []),
            dashboardDecisionCountsProvider.overrideWith((ref) async => const DashboardDecisionCounts(duplicates: 0, triage: 0, uncategorized: 0, noPhone: 0)),
            dashboardContactCountProvider.overrideWith((ref) async => 0),
            dashboardRecentContactsProvider.overrideWith((ref) async => const []),
            archivedContactsProvider.overrideWith((ref) async => const []),
            tagsProvider.overrideWith((ref) async => const []),
            lifeDomainsProvider.overrideWith((ref) async => const []),
            timelineEventsProvider.overrideWith((ref) async => const []),
          ],
          child: const TawasulApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(TawasulApp), findsOneWidget);
      expect(find.byType(StartupError), findsOneWidget);
      expect(find.text('تعذر فتح المخزن المحلي بأمان'), findsOneWidget);
    },
  );

  testWidgets('Arabic app covers contacts, add person, identity card, history, and settings', (tester) async {
    const contact = Contact(
      id: 'entity-1',
      displayName: 'أحمد',
      organization: 'مكتبة النور',
      tagNames: <String>['العملاء'],
      phones: <ContactPhone>[
        ContactPhone(
          id: 'phone-1',
          label: 'mobile',
          number: '+967 777 123 456',
          normalizedE164: '+967777123456',
          isPrimary: true,
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          startupProvider.overrideWith((ref) async => snapshot),
          defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
          contactsProvider('').overrideWith((ref) async => <Contact>[contact]),
          dashboardDecisionCountsProvider.overrideWith((ref) async => const DashboardDecisionCounts(duplicates: 0, triage: 0, uncategorized: 0, noPhone: 0)),
            dashboardContactCountProvider.overrideWith((ref) async => 1),
          dashboardRecentContactsProvider.overrideWith((ref) async => <Contact>[contact]),
          archivedContactsProvider.overrideWith((ref) async => const []),
          tagsProvider.overrideWith((ref) async => const []),
          lifeDomainsProvider.overrideWith((ref) async => const []),
          timelineEventsProvider.overrideWith((ref) async => const []),
          timelineForEntityProvider('entity-1').overrideWith((ref) async => const []),
          ownershipHistoryProvider('entity-1').overrideWith((ref) async => const []),
          contactDetailProvider('entity-1').overrideWith((ref) async => contact),
          trustHistoryProvider('entity-1').overrideWith((ref) async => const []),
          phoneIdentityHistoryProvider('entity-1').overrideWith((ref) async => const []),
          classificationHistoryForProvider('entity-1').overrideWith((ref) async => const []),
        ],
        child: const TawasulApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('التواصل الذكي'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.people_outline),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ContactsPage), findsOneWidget);
    final contactInList = find.descendant(
      of: find.byType(ContactsPage),
      matching: find.text('أحمد'),
    );
    expect(contactInList, findsOneWidget);

    await tester.tap(contactInList);
    await tester.pumpAndSettle();
    expect(find.byType(ContactDetailPage), findsOneWidget);
    expect(find.text('البيانات'), findsOneWidget);
    await tester.tap(find.text('السجل الزمني'));
    await tester.pumpAndSettle();
    expect(find.text('لا يوجد سجل بعد'), findsOneWidget);
    expect(tester.takeException(), isNull);

    Navigator.of(tester.element(find.byType(ContactDetailPage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.byType(ContactFormPage), findsOneWidget);
    expect(find.byIcon(Icons.person_outline), findsAtLeastNWidgets(1));

    Navigator.of(tester.element(find.byType(ContactFormPage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.settings_outlined),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('رمز الدولة الافتراضي'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
