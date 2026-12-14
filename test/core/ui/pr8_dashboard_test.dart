import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/app/dashboard_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/dashboard/dashboard_decision_counts.dart';
import 'package:tawasul_pro/core/identity/duplicate_intelligence_engine.dart';
import 'package:tawasul_pro/features/contacts/data/duplicate_intelligence_repository.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/duplicate_intelligence_page.dart';

void main() {
  testWidgets('dashboard refreshes without reading the hydrated contact list', (tester) async {
    var count = 0;
    var hydratedReads = 0;
    final container = ProviderContainer(overrides: [
      dashboardDecisionCountsProvider.overrideWith((ref) async => const DashboardDecisionCounts(duplicates: 1, triage: 2, uncategorized: 3, noPhone: 4)),
            dashboardContactCountProvider.overrideWith((ref) async => count),
      dashboardRecentContactsProvider.overrideWith((ref) async => const <Contact>[]),
      duplicateReviewSnapshotProvider.overrideWith((ref) async => const DuplicateReviewSnapshot(
        analysis: DuplicateIntelligenceResult(candidates: [], skippedBucketCount: 0, fineGrainedComparisons: 0, tier4EntityIds: []),
        entities: {},
      )),
      contactsProvider('').overrideWith((ref) async {
        hydratedReads++;
        return const <Contact>[];
      }),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: DashboardPage(
        onOpenContacts: (_) {},
        onOpenArchive: () {},
      )),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('0'), findsOneWidget);
    expect(hydratedReads, 0);
    count = 4280;
    container.invalidate(dashboardContactCountProvider);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('4280'), findsOneWidget);
    expect(hydratedReads, 0);
    await tester.ensureVisible(find.text('فحص التكرارات'));
    await tester.tap(find.text('فحص التكرارات'));
    await tester.pumpAndSettle();
    expect(find.byType(DuplicateIntelligencePage), findsOneWidget);
    // ignore: avoid_print
    print('PR9_TEST_PASS home_duplicate_entry');
    // ignore: avoid_print
    print('PR8_TEST_PASS dashboard_refresh_without_hydration');
  });
}
