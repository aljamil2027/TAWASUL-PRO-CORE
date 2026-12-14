import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/ui/app_copy.dart';
import 'package:tawasul_pro/core/ui/ltr_text.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
import 'package:tawasul_pro/features/classification/domain/classification_rule_engine.dart';
import 'package:tawasul_pro/features/classification/presentation/classification_workshop_page.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/contacts_page.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/import/presentation/import_page.dart';

class _FakeClassificationRepository implements ClassificationRepository {
  final List<WorkshopContact> _contacts;
  List<WorkshopContact> _matching(WorkshopFilter filter) =>
      filter.scope == WorkshopScope.uncategorized
          ? _contacts.where((item) => item.tagNames.isEmpty).toList()
          : _contacts;
  WorkshopFilter lastFilter = const WorkshopFilter();
  List<String> appliedIds = <String>[];
  int filterApplyCalls = 0;
  int archiveFilterCalls = 0;
  ClassificationAction? lastAction;
  String? lastTagName;

  @override
  Future<int> countMatching(WorkshopFilter filter) async => _matching(filter).length;

  @override
  Future<int> archiveMatchingFilter(WorkshopFilter filter) async {
    archiveFilterCalls++;
    return _matching(filter).length;
  }

  @override
  Future<int> archiveEntityIds(Iterable<String> entityIds) async => entityIds.length;

  @override
  Future<Map<String, int>> categoryCounts() async => const <String, int>{};

  @override
  Future<List<String>> matchingEntityIds(WorkshopFilter filter) async => _matching(filter).map((item) => item.id).toList();

  @override
  Stream<List<String>> matchingEntityIdChunks(WorkshopFilter filter, {int chunkSize = 400}) async* {
    final ids = _matching(filter).map((item) => item.id).toList();
    for (var start = 0; start < ids.length; start += chunkSize) {
      yield ids.skip(start).take(chunkSize).toList();
    }
  }

  @override
  Future<int> applyBatchToFilter({required WorkshopFilter filter, required ClassificationAction action, String? tagName, String? fromTagName, String source = 'bulk'}) async {
    filterApplyCalls++;
    appliedIds = _matching(filter).map((item) => item.id).toList();
    lastAction = action;
    lastTagName = tagName;
    return appliedIds.length;
  }

  @override
  Future<List<Map<String, Object?>>> recentClassificationHistory({int limit = 100}) async => const <Map<String, Object?>>[];

  @override
  Future<String> createCategory(String name) async => name;

  @override
  Future<void> renameCategory(String categoryId, String name) async {}

  @override
  Future<int> deleteCategory(String categoryId) async => 0;

  @override
  Future<List<Map<String, Object?>>> classificationHistoryFor(String entityId) async => const <Map<String, Object?>>[];

  _FakeClassificationRepository(this._contacts);

  @override
  Future<List<WorkshopContact>> list(WorkshopFilter filter) async {
    lastFilter = filter;
    return _matching(filter);
  }

  @override
  Future<ClassificationBatchResult> applyBatch({
    required List<String> entityIds,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
    String source = 'bulk',
  }) async {
    appliedIds = entityIds;
    lastAction = action;
    lastTagName = tagName;
    return ClassificationBatchResult(
      action: action,
      tagName: tagName ?? '',
      affectedCount: entityIds.length,
    );
  }
}

void main() {
  testWidgets('large RTL workshop, contacts and import at 2x text', (tester) async {
    final repository = _FakeClassificationRepository(const []);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final page in const <Widget>[ClassificationWorkshopPage(), ContactsPage(), ImportPage()]) {
      await tester.pumpWidget(ProviderScope(overrides: [
        classificationRepositoryProvider.overrideWith((ref) async => repository),
        tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
        importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
        contactsProvider('').overrideWith((ref) async => const [Contact(id: 'a', displayName: 'جهة اتصال')]),
        categoryAdoptionSummaryProvider.overrideWith((ref) async => null),
        categoryCountsProvider.overrideWith((ref) async => const <String, int>{}),
        classificationRulesListProvider.overrideWith((ref) async => const <ClassificationRuleDto>[]),
        classificationScanProvider.overrideWith((ref) async => const ClassificationScanResult(
          suggestions: <ClassificationSuggestion>[], groupedCategoryCounts: <String, int>{},
          ruleEvaluations: 0, eligibleContactsCount: 0, enabledRulesCount: 0,
          alreadyAssignedPairs: 0, dismissedPairs: 0,
        )),
        recentClassificationHistoryProvider.overrideWith((ref) async => const <Map<String, Object?>>[]),
      ], child: MaterialApp(locale: const Locale('ar'), supportedLocales: const [Locale('ar')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(data: const MediaQueryData(size: Size(390, 844), textScaler: TextScaler.linear(2)),
          child: Directionality(textDirection: TextDirection.rtl, child: page)))));
      // ignore: avoid_print
      print('PR7_TRACE layout mounted ${page.runtimeType}');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      // ignore: avoid_print
      print('PR7_TRACE layout checked ${page.runtimeType}');
    }
    expect(bulkNumber(3906), '3,906');
    // ignore: avoid_print
    print('PR7_TEST_PASS layout');
  });

  testWidgets('Arabic classification workshop filters and applies a batch tag', (tester) async {
    final repository = _FakeClassificationRepository(<WorkshopContact>[
      const WorkshopContact(
        id: 'c1',
        displayName: 'أحمد',
        primaryPhone: '+967777123456',
        normalizedE164: '+967777123456',
        operatorPrefix: '+96777',
        tagNames: <String>['العملاء'],
        importBatchId: '',
      ),
      const WorkshopContact(
        id: 'c2',
        displayName: 'مريم',
        primaryPhone: '+9677333444',
        normalizedE164: '+9677333444',
        operatorPrefix: '+96773',
        tagNames: <String>[],
        importBatchId: '',
      ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          classificationRepositoryProvider.overrideWith((ref) async => repository),
          tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
          importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
          contactsProvider('').overrideWith((ref) async => const <Contact>[]),
          categoryAdoptionSummaryProvider.overrideWith((ref) async => const <String, int>{'adopted': 2, 'added': 17}),
          categoryCountsProvider.overrideWith((ref) async => const <String, int>{}),
          recentClassificationHistoryProvider.overrideWith((ref) async => const <Map<String, Object?>>[]),
        ],
        child: MaterialApp(
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: ClassificationWorkshopPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('مركز التحكم بالجهات'), findsOneWidget);
    expect(find.text('تم تبنّي 2 تصنيفاً قائماً وإضافة 17 تصنيفاً افتراضياً'), findsOneWidget);
    expect(find.text('بدون تصنيف'), findsWidgets);
    expect(find.text('البحث النصي'), findsOneWidget);
    expect(find.text('تطبيق'), findsNothing);
    expect(find.text('أحمد'), findsOneWidget);

    final uncategorizedChip = find.widgetWithText(ChoiceChip, 'غير مصنف');
    await tester.ensureVisible(uncategorizedChip);
    await tester.tap(uncategorizedChip);
    await tester.pumpAndSettle();
    expect(repository.lastFilter.scope, WorkshopScope.uncategorized);

    final firstContact = find.byKey(const ValueKey<String>('workshop-contact-c2'));
    await tester.ensureVisible(firstContact);
    await tester.tap(firstContact);
    await tester.pumpAndSettle();
    expect(find.text('المحدد: 1'), findsOneWidget);
    expect(find.text('تطبيق'), findsOneWidget);
    final tagField = find.byKey(const ValueKey<String>('workshop-tag'));
    await tester.enterText(tagField, 'مهم');
    expect(tester.widget<TextFormField>(tagField).controller!.text, 'مهم');
    final applyButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey<String>('workshop-apply')),
    );
    expect(applyButton.onPressed, isNotNull);
    final applyButtonFinder = find.byKey(const ValueKey<String>('workshop-apply'));
    await tester.ensureVisible(applyButtonFinder);
    await tester.tap(applyButtonFinder);
    await tester.pumpAndSettle();

    expect(repository.appliedIds, contains('c2'));
    expect(repository.lastAction, ClassificationAction.assign);
    expect(repository.lastTagName, 'مهم');
    expect(find.text('تم تطبيق الإجراء على 1 جهة.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS RTL workshop filter, selection, and categorization widget');
  });


  testWidgets('RTL one-time adoption banner shows numeric counts then acknowledges once', (tester) async {
    var visible = true;
    var acknowledgements = 0;
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: visible
                ? CategoryAdoptionSummaryBanner(
                    summary: const <String, int>{'adopted': 4, 'added': 15},
                    onAcknowledge: () {
                      acknowledgements++;
                      setState(() => visible = false);
                    },
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('تم تبنّي 4 تصنيفاً قائماً وإضافة 15 تصنيفاً افتراضياً'), findsOneWidget);
    await tester.tap(find.text('حسناً'));
    await tester.pumpAndSettle();
    expect(acknowledgements, 1);
    expect(find.text('تم تبنّي 4 تصنيفاً قائماً وإضافة 15 تصنيفاً افتراضياً'), findsNothing);
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS RTL one-time adoption banner acknowledges numeric counts');
  });

  testWidgets('RTL bulk control selects all matching rows, categorizes, exposes five trust tiers, and confirms reversible archive', (tester) async {
    // ignore: avoid_print
    print('BULK_WIDGET_TEST start');
    final repository = _FakeClassificationRepository(<WorkshopContact>[
      const WorkshopContact(id: 'bulk-a', displayName: '+201118847953', primaryPhone: '', normalizedE164: '', operatorPrefix: '', tagNames: <String>[], importBatchId: ''),
      const WorkshopContact(id: 'bulk-b', displayName: 'باء', primaryPhone: '', normalizedE164: '', operatorPrefix: '', tagNames: <String>[], importBatchId: ''),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        classificationRepositoryProvider.overrideWith((ref) async => repository),
        tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
        importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
        contactsProvider('').overrideWith((ref) async => const <Contact>[]),
        categoryAdoptionSummaryProvider.overrideWith((ref) async => null),
        categoryCountsProvider.overrideWith((ref) async => const <String, int>{}),
        classificationRulesListProvider.overrideWith((ref) async => const <ClassificationRuleDto>[]),
        classificationScanProvider.overrideWith((ref) async => const ClassificationScanResult(
          suggestions: <ClassificationSuggestion>[], groupedCategoryCounts: <String, int>{},
          ruleEvaluations: 0, eligibleContactsCount: 0, enabledRulesCount: 0,
          alreadyAssignedPairs: 0, dismissedPairs: 0,
        )),
        recentClassificationHistoryProvider.overrideWith((ref) async => const <Map<String, Object?>>[]),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
        home: const Directionality(textDirection: TextDirection.rtl, child: ClassificationWorkshopPage()),
      ),
    ));
    // ignore: avoid_print
    print('BULK_WIDGET_TEST pumped_widget');
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('BULK_WIDGET_TEST settled_initial');
    final phoneName = find.descendant(
      of: find.byKey(const ValueKey<String>('workshop-contact-bulk-a')),
      matching: find.text('+201118847953'),
    );
    expect(phoneName, findsOneWidget);
    expect(tester.widget<Text>(phoneName).textDirection, TextDirection.ltr);
    expect(find.ancestor(of: phoneName, matching: find.byType(LtrText)), findsOneWidget);
    final selectAll = find.byKey(const ValueKey<String>('select-all-matching'));
    await tester.ensureVisible(selectAll);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('BULK_WIDGET_TEST selected_all');
    expect(find.text('تم تحديد 2 جهة مطابقة للفلتر الحالي.'), findsOneWidget);
    final tag = find.byKey(const ValueKey<String>('workshop-tag'));
    await tester.ensureVisible(tag);
    await tester.enterText(tag, 'تصنيف جماعي');
    final apply = find.byKey(const ValueKey<String>('workshop-apply'));
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(repository.filterApplyCalls, 1);
    expect(repository.appliedIds, <String>['bulk-a', 'bulk-b']);
    expect(repository.lastTagName, 'تصنيف جماعي');
    // ignore: avoid_print
    print('BULK_WIDGET_TEST categorized');

    await tester.ensureVisible(find.text('إجراءات جماعية'));
    await tester.tap(find.text('إجراءات جماعية'));
    await tester.pump(const Duration(milliseconds: 200));
    final trustPicker = find.byType(DropdownButtonFormField<TrustLevel>);
    await tester.ensureVisible(trustPicker);
    await tester.tap(find.text('غير متأكد منه'));
    await tester.pumpAndSettle();
    for (final tier in <String>['ثقة جداً', 'ثقة', 'غير متأكد منه', 'غير ثقة', 'غير ثقة مطلقاً']) {
      expect(find.text(tier), findsWidgets);
    }
    await tester.tap(find.text('ثقة جداً').last);
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('BULK_WIDGET_TEST trust_updated');

    await tester.ensureVisible(selectAll);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    final archive = find.text('أرشفة آمنة');
    await tester.ensureVisible(archive);
    await tester.tap(archive);
    await tester.pumpAndSettle();
    expect(find.text('أرشفة الجهات (يمكن استعادتها لاحقاً)'), findsOneWidget);
    expect(find.text('سيتم تطبيق الإجراء على 2 جهة نشطة. هل تريد المتابعة؟'), findsOneWidget);
    await tester.tap(find.text('تأكيد'));
    await tester.pumpAndSettle();
    expect(repository.archiveFilterCalls, 1);
    expect(find.text('تمت أرشفة 2 جهة بأمان.'), findsOneWidget);
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS RTL Select All matching, bulk categorize, five-tier trust picker, reversible archive confirmation');
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('C15 RTL grouped suggestions show match-strength badges and classification history', (tester) async {
    final categories = _FakeClassificationRepository(const <WorkshopContact>[]);
    final result = ClassificationScanResult(
      suggestions: const <ClassificationSuggestion>[
        ClassificationSuggestion(entityId: 'suggest-a', ruleId: 'rule-a', ruleName: 'قاعدة أ', categoryId: 'cat-a', categoryName: 'الأصدقاء', matchStrength: MatchStrength.contains),
        ClassificationSuggestion(entityId: 'suggest-b', ruleId: 'rule-b', ruleName: 'قاعدة ب', categoryId: 'cat-a', categoryName: 'الأصدقاء', matchStrength: MatchStrength.equals),
      ],
      groupedCategoryCounts: const <String, int>{'الأصدقاء': 2},
      ruleEvaluations: 2, eligibleContactsCount: 2, enabledRulesCount: 1, alreadyAssignedPairs: 0, dismissedPairs: 0,
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        classificationRepositoryProvider.overrideWith((ref) async => categories),
        classificationRulesListProvider.overrideWith((ref) async => const <ClassificationRuleDto>[]),
        classificationScanProvider.overrideWith((ref) async => result),
        tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
        importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
        contactsProvider('').overrideWith((ref) async => const <Contact>[]),
        categoryAdoptionSummaryProvider.overrideWith((ref) async => null),
        categoryCountsProvider.overrideWith((ref) async => const <String, int>{}),
        recentClassificationHistoryProvider.overrideWith((ref) async => <Map<String, Object?>>[
          <String, Object?>{'action': 'assigned', 'category_name_snapshot': 'الأصدقاء', 'source': 'bulk', 'changed_at_utc': '2026-01-02T00:00:00Z'},
        ]),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
        home: const Directionality(textDirection: TextDirection.rtl, child: ClassificationWorkshopPage()),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('القواعد والاقتراحات'));
    await tester.pumpAndSettle();
    expect(find.text('قوة التطابق: جزئي'), findsOneWidget);
    expect(find.text('قوة التطابق: مطابق تماماً'), findsOneWidget);
    expect(find.textContaining('confidenceScore'), findsNothing);
    await tester.tap(find.text('السجل'));
    await tester.pumpAndSettle();
    expect(find.text('إضافة · الأصدقاء'), findsOneWidget);
    expect(find.textContaining('إجراء جماعي · '), findsOneWidget);
    expect(find.textContaining('يناير 2026'), findsOneWidget);
    final localTime = localArabicTime('2026-01-02T00:00:00Z');
    expect(find.text('إجراء جماعي · $localTime'), findsOneWidget);
    expect(find.textContaining('2026-01-02T00:00:00Z'), findsNothing);
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS C15 RTL grouped suggestions, قوة التطابق badge without confidenceScore, and history view');
  }, timeout: const Timeout(Duration(seconds: 60)));
}
