import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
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
  ClassificationAction? lastAction;
  String? lastTagName;

  @override
  Future<int> countMatching(WorkshopFilter filter) async => _matching(filter).length;

  @override
  Future<int> archiveMatchingFilter(WorkshopFilter filter) async => _matching(filter).length;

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
  });
}
