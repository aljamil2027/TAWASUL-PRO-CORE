import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/triage/data/number_triage_repository.dart';
import 'package:tawasul_pro/features/triage/domain/triage_models.dart';
import 'package:tawasul_pro/features/triage/presentation/number_triage_page.dart';

class _FakeTriageRepository implements NumberTriageRepository {
  @override
  Future<void> chooseService(String id, ServiceChoice choice) async => throw UnsupportedError('unused');

  final List<NumberTriageItem> _items;
  final List<String> promoted = <String>[];
  final List<String> deleted = <String>[];
  String? lastEditedNumber;

  _FakeTriageRepository(this._items);

  @override
  Future<List<NumberTriageItem>> list(TriageIssueFilter filter) async {
    final issueType = filter.issueType;
    return _items
        .where(
          (item) =>
              item.status == TriageItemStatus.pending &&
              (issueType == null || item.issueType == issueType),
        )
        .toList(growable: false);
  }

  @override
  Future<int> pendingCount() async =>
      _items.where((item) => item.status == TriageItemStatus.pending).length;

  @override
  Future<String> promote(String id, {String? editedRawNumber}) async {
    final index = _items.indexWhere((item) => item.id == id);
    lastEditedNumber = editedRawNumber;
    _items[index] = _items[index].copyWith(
      status: TriageItemStatus.promoted,
      rawNumber: editedRawNumber,
      normalizedE164: '+967777123456',
      entityId: 'entity-$id',
    );
    promoted.add(id);
    return 'entity-$id';
  }

  @override
  Future<void> linkToExisting(String id, String entityId, {String? editedRawNumber}) async {
    final index = _items.indexWhere((item) => item.id == id);
    _items[index] = _items[index].copyWith(
      status: TriageItemStatus.promoted,
      rawNumber: editedRawNumber,
      normalizedE164: '+967777123456',
      entityId: entityId,
    );
  }

  @override
  Future<int> deleteMany(Iterable<String> ids) async {
    final idSet = ids.toSet();
    for (var index = 0; index < _items.length; index++) {
      if (idSet.contains(_items[index].id)) {
        _items[index] = _items[index].copyWith(status: TriageItemStatus.deleted);
        deleted.add(_items[index].id);
      }
    }
    return idSet.length;
  }
}

void main() {
  NumberTriageItem item({
    required String id,
    required String displayName,
    required String rawNumber,
    required TriageIssueType issueType,
    required String createdAtUtc,
  }) {
    return NumberTriageItem(
      id: id,
      sourceType: ImportSourceType.csv,
      sourceLabel: 'flagged.csv',
      sourceCandidateId: id,
      displayName: displayName,
      rawNumber: rawNumber,
      normalizedE164: '',
      issueType: issueType,
      createdAtUtc: createdAtUtc,
    );
  }

  testWidgets('Arabic triage center filters, edits, promotes, and bulk deletes', (tester) async {
    final repository = _FakeTriageRepository(<NumberTriageItem>[
      item(
        id: 't1',
        displayName: 'رقم ناقص',
        rawNumber: '12345',
        issueType: TriageIssueType.incompletePhone,
        createdAtUtc: '2026-01-02T00:00:00Z',
      ),
      item(
        id: 't2',
        displayName: 'خدمة USSD',
        rawNumber: '*500#',
        issueType: TriageIssueType.serviceCode,
        createdAtUtc: '2026-01-01T00:00:00Z',
      ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          numberTriageRepositoryProvider.overrideWith((ref) async => repository),
        ],
        child: MaterialApp(
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: NumberTriagePage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('مركز فرز الأرقام'), findsOneWidget);
    expect(find.widgetWithText(AppBar, 'مراجعة الاستيراد'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'مركز فرز الأرقام'), findsOneWidget);
    expect(find.text('أكواد خدمة'), findsOneWidget);
    expect(find.text('رقم ناقص'), findsOneWidget);
    expect(find.text('حذف المحدد'), findsOneWidget);

    await tester.tap(find.text('أكواد خدمة'));
    await tester.pumpAndSettle();
    expect(find.text('خدمة USSD'), findsOneWidget);
    expect(find.text('رقم ناقص'), findsNothing);

    await tester.tap(find.text('كل الحالات'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('triage-t1')),
      '0777123456',
    );
    await tester.tap(find.byKey(const ValueKey<String>('triage-promote-t1')));
    await tester.pumpAndSettle();
    expect(repository.promoted, contains('t1'));
    expect(repository.lastEditedNumber, '0777123456');
    expect(find.text('رقم ناقص'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('triage-select-t2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف المحدد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await tester.pumpAndSettle();
    expect(repository.deleted, contains('t2'));
    expect(tester.takeException(), isNull);
  });
}
