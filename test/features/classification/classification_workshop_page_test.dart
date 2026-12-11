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
  WorkshopFilter lastFilter = const WorkshopFilter();
  List<String> appliedIds = <String>[];
  ClassificationAction? lastAction;
  String? lastTagName;

  _FakeClassificationRepository(this._contacts);

  @override
  Future<List<WorkshopContact>> list(WorkshopFilter filter) async {
    lastFilter = filter;
    return _contacts;
  }

  @override
  Future<ClassificationBatchResult> applyBatch({
    required List<String> entityIds,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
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
        overrides: <Override>[
          classificationRepositoryProvider.overrideWith((ref) async => repository),
          tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
          importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
          contactsProvider('').overrideWith((ref) async => const <Contact>[]),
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

    expect(find.text('ورشة التصنيف'), findsOneWidget);
    expect(find.text('بدون تصنيف'), findsWidgets);
    expect(find.text('بحث FTS5'), findsOneWidget);
    expect(find.text('تطبيق على المحدد'), findsOneWidget);
    expect(find.text('أحمد'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'بدون تصنيف'));
    await tester.pumpAndSettle();
    expect(repository.lastFilter.scope, WorkshopScope.uncategorized);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('workshop-tag')),
      'مهم',
    );
    await tester.tap(find.text('تطبيق على المحدد'));
    await tester.pumpAndSettle();

    expect(repository.appliedIds, contains('c1'));
    expect(repository.lastAction, ClassificationAction.assign);
    expect(repository.lastTagName, 'مهم');
    expect(find.text('تم تطبيق الإجراء على 1 سجل.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
