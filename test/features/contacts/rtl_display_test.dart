import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/contact_detail_page.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/import/presentation/import_page.dart';

/// Sprint 1 proof (E): inside the Arabic RTL app, every phone number display
/// and every imported filename (`جهات الاتصال.vcf`) renders with an explicit
/// left-to-right direction so `+967…` and file extensions never invert.
void main() {
  testWidgets(
    'a +967 phone number renders LTR inside the RTL contact profile',
    (tester) async {
      const contact = Contact(
        id: 'entity-1',
        displayName: 'أحمد',
        phones: <ContactPhone>[
          ContactPhone(
            id: 'phone-1',
            label: 'mobile',
            number: '+967777123456',
            normalizedE164: '+967777123456',
            phoneType: PhoneType.personal,
            isPrimary: true,
          ),
          ContactPhone(
            id: 'phone-2',
            label: 'work',
            number: '+967123456789',
            normalizedE164: '+967123456789',
            phoneType: PhoneType.work,
            isActive: false,
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            contactDetailProvider('entity-1')
                .overrideWith((ref) async => contact),
            trustHistoryProvider('entity-1')
                .overrideWith((ref) async => const []),
            phoneIdentityHistoryProvider('entity-1')
                .overrideWith((ref) async => const []),
            timelineForEntityProvider('entity-1')
                .overrideWith((ref) async => const []),
            ownershipHistoryProvider('entity-1')
                .overrideWith((ref) async => const []),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: ContactDetailPage(contact: contact),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // Each displayed number is a Text pinned to LTR…
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == '+967777123456' &&
              widget.textDirection == TextDirection.ltr,
        ),
        findsWidgets,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == '+967123456789' &&
              widget.textDirection == TextDirection.ltr,
        ),
        findsWidgets,
      );
      // …inside an explicit LTR Directionality island, even though the page
      // itself is laid out right-to-left.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Directionality &&
              widget.textDirection == TextDirection.ltr,
        ),
        findsWidgets,
      );
      // The page really is RTL: the tab labels flow right-to-left.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Directionality &&
              widget.textDirection == TextDirection.rtl,
        ),
        findsWidgets,
      );
    },
  );

  testWidgets(
    'an imported .vcf filename renders LTR in the import history',
    (tester) async {
      const job = ImportJobRecord(
        id: 'job-1',
        sourceType: ImportSourceType.vcf,
        sourceLabel: 'جهات الاتصال.vcf',
        status: ImportJobStatus.committed,
        totalRows: 12,
        insertedCount: 12,
        mergedCount: 0,
        skippedCount: 0,
        createdAtUtc: '2026-12-01T08:00:00.000Z',
        committedAtUtc: '2026-12-01T08:01:00.000Z',
        rolledBackAtUtc: null,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            importJobsProvider
                .overrideWith((ref) async => const <ImportJobRecord>[job]),
          ],
          child: MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: ImportHistorySection(
                  onRollback: (job) async {},
                  busy: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('\u2066\u2068جهات الاتصال\u2069\u200e.vcf\u2069'), findsOneWidget);
      // The filename Text carries an explicit LTR direction, so the `.vcf`
      // extension can never be reordered by the RTL environment.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == '\u2066\u2068جهات الاتصال\u2069\u200e.vcf\u2069' &&
              widget.textDirection == TextDirection.ltr,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Directionality &&
              widget.textDirection == TextDirection.ltr,
        ),
        findsWidgets,
      );
    },
  );
}
