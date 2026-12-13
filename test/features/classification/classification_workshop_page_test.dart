import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/storage/encrypted_database.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/data/classification_rules_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
import 'package:tawasul_pro/features/classification/domain/classification_rule_engine.dart';
import 'package:tawasul_pro/features/classification/presentation/classification_workshop_page.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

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

class _TestEncryptedDatabase extends EncryptedDatabase {
  final sqlcipher.Database handle;

  _TestEncryptedDatabase(this.handle);

  @override
  sqlcipher.Database get database => handle;
}

void main() {
  setUpAll(() => sqfliteFfiInit());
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
    expect(find.text('بحث FTS5'), findsOneWidget);
    expect(find.text('تطبيق'), findsOneWidget);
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
    // ignore: avoid_print
    print('ADOPTION_WIDGET_TEST before_database');
    final database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await DatabaseSchema.create(database, DatabaseSchema.version);
    await DatabaseSchema.ensureSprint3ARuleSchema(database);
    // ignore: avoid_print
    print('ADOPTION_WIDGET_TEST after_schema');
    await database.insert('app_settings', <String, Object?>{
      'key': 'sprint3a_adoption_summary_acked', 'value': '0', 'updated_at_utc': '2026-01-01T00:00:00Z',
    });
    var summaryReads = 0;
    final encrypted = _TestEncryptedDatabase(database);
    final repository = _FakeClassificationRepository(const <WorkshopContact>[]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        encryptedDatabaseProvider.overrideWith((ref) async => encrypted),
        categoryAdoptionSummaryProvider.overrideWith((ref) async {
          // ignore: avoid_print
          print('ADOPTION_WIDGET_TEST summary_read=$summaryReads');
          summaryReads++;
          return summaryReads == 1 ? const <String, int>{'adopted': 4, 'added': 15} : null;
        }),
        classificationRepositoryProvider.overrideWith((ref) async => repository),
        classificationRulesRepositoryProvider.overrideWith((ref) async => ClassificationRulesRepository(
          database: database, categories: repository,
        )),
        tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
        importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
        contactsProvider('').overrideWith((ref) async => const <Contact>[]),
        categoryCountsProvider.overrideWith((ref) async => const <String, int>{}),
        classificationScanProvider.overrideWith((ref) async => const ClassificationScanResult(
          suggestions: <ClassificationSuggestion>[], groupedCategoryCounts: <String, int>{},
          ruleEvaluations: 0, eligibleContactsCount: 0, enabledRulesCount: 0,
          alreadyAssignedPairs: 0, dismissedPairs: 0,
        )),
        recentClassificationHistoryProvider.overrideWith((ref) async => const <Map<String, Object?>>[]),
      ],
      child: const MaterialApp(home: Directionality(textDirection: TextDirection.rtl, child: ClassificationWorkshopPage())),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('تم تبنّي 4 تصنيفاً قائماً وإضافة 15 تصنيفاً افتراضياً'), findsOneWidget);
    await tester.tap(find.text('حسناً'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect((await database.query('app_settings', columns: <String>['value'], where: 'key = ?', whereArgs: const <Object?>['sprint3a_adoption_summary_acked'])).single['value'], '1');
    expect(find.text('تم تبنّي 4 تصنيفاً قائماً وإضافة 15 تصنيفاً افتراضياً'), findsNothing);
    expect(summaryReads, greaterThanOrEqualTo(2));
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS RTL one-time adoption banner acknowledges numeric counts');
    await database.close();
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('RTL bulk control selects all matching rows, categorizes, exposes five trust tiers, and confirms reversible archive', (tester) async {
    final repository = _FakeClassificationRepository(<WorkshopContact>[
      const WorkshopContact(id: 'bulk-a', displayName: 'ألف', primaryPhone: '', normalizedE164: '', operatorPrefix: '', tagNames: <String>[], importBatchId: ''),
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
        classificationScanProvider.overrideWith((ref) async => const ClassificationScanResult(
          suggestions: <ClassificationSuggestion>[], groupedCategoryCounts: <String, int>{},
          ruleEvaluations: 0, eligibleContactsCount: 0, enabledRulesCount: 0,
          alreadyAssignedPairs: 0, dismissedPairs: 0,
        )),
        recentClassificationHistoryProvider.overrideWith((ref) async => const <Map<String, Object?>>[]),
      ],
      child: const MaterialApp(home: Directionality(textDirection: TextDirection.rtl, child: ClassificationWorkshopPage())),
    ));
    await tester.pumpAndSettle();
    final selectAll = find.byKey(const ValueKey<String>('select-all-matching'));
    await tester.ensureVisible(selectAll);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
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

    final trustPicker = find.byType(DropdownButtonFormField<TrustLevel>);
    await tester.ensureVisible(trustPicker);
    await tester.tap(trustPicker);
    await tester.pumpAndSettle();
    for (final tier in <String>['ثقة جداً', 'ثقة', 'غير متأكد منه', 'غير ثقة', 'غير ثقة مطلقاً']) {
      expect(find.text(tier), findsWidgets);
    }
    await tester.tap(find.text('ثقة جداً').last);
    await tester.pumpAndSettle();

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
  });

  testWidgets('C15 RTL grouped suggestion approval shows match-strength badges and classification history', (tester) async {
    final database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await DatabaseSchema.create(database, DatabaseSchema.version);
    await DatabaseSchema.ensureSprint3ARuleSchema(database);
    await database.insert('tags', <String, Object?>{
      'id': 'cat-a', 'name': 'الأصدقاء', 'slug': 'widget-friends',
      'created_at_utc': '2026-01-01T00:00:00Z',
    });
    final categories = _FakeClassificationRepository(const <WorkshopContact>[]);
    final rules = ClassificationRulesRepository(database: database, categories: categories);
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
        classificationRulesRepositoryProvider.overrideWith((ref) async => rules),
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
      child: const MaterialApp(home: Directionality(textDirection: TextDirection.rtl, child: ClassificationWorkshopPage())),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('قواعد التصنيف والاقتراحات'));
    await tester.pumpAndSettle();
    expect(find.text('قوة التطابق: جزئي'), findsOneWidget);
    expect(find.text('قوة التطابق: مطابق تماماً'), findsOneWidget);
    expect(find.textContaining('confidenceScore'), findsNothing);
    await tester.tap(find.text('اعتماد الكل'));
    await tester.pumpAndSettle();
    expect(find.text('اعتماد كل الاقتراحات'), findsOneWidget);
    await tester.tap(find.text('تأكيد'));
    await tester.pumpAndSettle();
    expect(categories.appliedIds, <String>['suggest-a', 'suggest-b']);
    expect(categories.lastAction, ClassificationAction.assign);
    await tester.tap(find.text('سجل التصنيف'));
    await tester.pumpAndSettle();
    expect(find.text('assigned · الأصدقاء'), findsOneWidget);
    expect(find.text('bulk · 2026-01-02T00:00:00Z'), findsOneWidget);
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS C15 RTL grouped suggestion batch approval, قوة التطابق badge, and history view');
    await database.close();
  });
}
