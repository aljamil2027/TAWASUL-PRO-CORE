import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/ui/ltr_text.dart';
import 'package:tawasul_pro/features/import/data/device_contacts_importer.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';
import 'package:tawasul_pro/features/import/presentation/import_page.dart';

import '../../support/import_first_fixture.dart';

class _ContactsChannel implements DeviceContactsChannel {
  final List<String> calls;
  final Future<List<Map<String, Object?>>>? pending;

  _ContactsChannel(this.calls, {this.pending});

  @override
  Future<DeviceContactsPermissionStatus> requestPermission() async {
    calls.add('permission');
    return DeviceContactsPermissionStatus.granted;
  }

  @override
  Future<List<Map<String, Object?>>> readContacts() async {
    calls.add('contacts');
    final future = pending;
    if (future != null) {
      return future;
    }
    return <Map<String, Object?>>[
      <String, Object?>{
        'displayName': 'اسم اصطناعي',
        'phones': <Map<String, Object?>>[
          <String, Object?>{'number': '+967777123456', 'label': 'mobile'},
        ],
      },
    ];
  }
}

class _Repository implements ImportRepository {
  final List<String> calls;
  final Future<List<ExistingEntityForDuplicate>>? pendingSnapshot;
  int snapshotReads = 0;
  int previewWrites = 0;
  ImportAnalysis? committedAnalysis;

  _Repository(this.calls, {this.pendingSnapshot});

  @override
  String get defaultCountryCode => '+967';

  @override
  Future<List<ExistingEntityForDuplicate>> duplicateSnapshot() async {
    calls.add('snapshot');
    snapshotReads++;
    final future = pendingSnapshot;
    if (future != null) {
      return future;
    }
    return const <ExistingEntityForDuplicate>[];
  }

  @override
  Future<ImportAnalysis> prepare(ImportAnalysis analysis, List<ExistingEntityForDuplicate> existing) async => analysis;

  @override
  Future<String> createPreviewJob(ImportAnalysis analysis) async {
    previewWrites++;
    return 'preview';
  }

  @override
  Future<void> commit(
    String jobId,
    ImportAnalysis analysis, {
    ImportProgressCallback? onProgress,
    int chunkSize = 500,
  }) async {
    calls.add('commit');
    committedAnalysis = analysis;
    onProgress?.call(
      ImportProgress(
        processed: analysis.totalRows,
        total: analysis.totalRows,
        phase: 'اكتمل الإدراج',
      ),
    );
  }

  @override
  Future<ImportJobRecord?> findJob(String id) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected repository write.');
}

class _ControlledWorker extends ImportAnalysisWorker {
  final List<String> calls;
  final Completer<ImportAnalysis> completion = Completer<ImportAnalysis>();
  ImportAnalysisProgressCallback? progressCallback;
  int analysisCalls = 0;

  _ControlledWorker(this.calls);

  @override
  Future<ImportAnalysis> analyze({
    required ImportSourceType sourceType,
    required String sourceLabel,
    required List<ExistingEntityForDuplicate> existing,
    List<int>? bytes,
    List<DeviceContactInput>? contacts,
    List<ImportContactRow>? rows,
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
    ImportAnalysisProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) {
    calls.add('analysis');
    analysisCalls++;
    progressCallback = onProgress;
    return completion.future;
  }

  @override
  void cancel() {
    super.cancel();
    if (analysisCalls > 0 && !completion.isCompleted) {
      completion.completeError(const ImportAnalysisCancelled());
    }
  }

  void emit(ImportProgress progress) => progressCallback?.call(progress);
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required _Repository repository,
  required _ContactsChannel channel,
  required ImportAnalysisWorker Function() workerFactory,
  ImportTimeouts timeouts = const ImportTimeouts(),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        importRepositoryProvider.overrideWith((ref) async {
          repository.calls.add('repository');
          return repository;
        }),
        importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
        pendingDuplicateCountProvider.overrideWith((ref) async => 0),
      ],
      child: MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: ImportPage(
            deviceContacts: DeviceContactsImporter(channel: channel),
            workerFactory: workerFactory,
            timeouts: timeouts,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _beginDeviceImport(WidgetTester tester) async {
  await tester.tap(find.text('جهات اتصال الهاتف'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  expect(find.text('صلاحية جهات الاتصال'), findsOneWidget);
  await tester.tap(find.text('متابعة وطلب الصلاحية'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<_Repository> _showPreview(WidgetTester tester, ImportAnalysis analysis) async {
  final calls = <String>[];
  final repository = _Repository(calls);
  final worker = _ControlledWorker(calls);
  await _pumpPage(
    tester,
    repository: repository,
    channel: _ContactsChannel(calls),
    workerFactory: () => worker,
  );
  await _beginDeviceImport(tester);
  worker.completion.complete(analysis);
  await tester.pumpAndSettle();
  expect(repository.previewWrites, 1);
  return repository;
}

const _cancelKey = ValueKey<String>('import-analysis-cancel');
const _retryKey = ValueKey<String>('import-analysis-retry');

void _pass(String name) {
  // Static test labels only; this line is emitted after the assertions.
  // ignore: avoid_print
  print('IMPORT_TEST_PASS test/features/import/import_progress_page_test.dart: $name');
}

void main() {
  testWidgets(
    'Arabic RTL progress shows real phase counts and Cancel resets busy state without DB writes',
    (tester) async {
      final calls = <String>[];
      final repository = _Repository(calls);
      final worker = _ControlledWorker(calls);
      await _pumpPage(
        tester,
        repository: repository,
        channel: _ContactsChannel(calls),
        workerFactory: () => worker,
      );

      await tester.tap(find.text('جهات اتصال الهاتف'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('صلاحية جهات الاتصال'), findsOneWidget);
      expect(calls, isEmpty); // No database/repository wait before permission.
      await tester.tap(find.text('متابعة وطلب الصلاحية'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, <String>['permission', 'contacts', 'repository', 'snapshot', 'analysis']);

      worker.emit(const ImportProgress(phase: 'deduplicate', processed: 2210, total: 4333));
      await tester.pump();
      expect(find.text('التحليل'), findsOneWidget);
      expect(find.text('2,210 / 4,333'), findsOneWidget);
      expect(Directionality.of(tester.element(find.text('التحليل'))), TextDirection.rtl);
      expect(tester.widget<Text>(find.text('2,210 / 4,333')).textDirection, TextDirection.ltr);
      expect(
        tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
        closeTo(2210 / 4333, .00001),
      );
      expect(find.widgetWithText(OutlinedButton, 'إلغاء'), findsOneWidget);
      await tester.tap(find.byKey(_cancelKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(worker.isCancelled, isTrue);
      expect(find.byKey(_cancelKey), findsNothing);
      expect(find.text('اختر مصدراً محلياً'), findsOneWidget);
      expect(repository.previewWrites, 0);
      worker.emit(const ImportProgress(phase: 'deduplicate', processed: 4333, total: 4333));
      await tester.pump();
      expect(find.text('4,333 / 4,333'), findsNothing);
      expect(find.text('اختر مصدراً محلياً'), findsOneWidget);

      // An enabled source chooser proves _busy was cleared, not just hidden.
      await tester.tap(find.text('جهات اتصال الهاتف'));
      await tester.pump();
      expect(find.text('صلاحية جهات الاتصال'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('إلغاء')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(repository.previewWrites, 0);
      expect(tester.takeException(), isNull);
      _pass(
        'Arabic RTL progress shows real phase counts and Cancel resets busy state without DB writes',
      );
    },
  );

  for (final stage in <String>['contacts', 'snapshot', 'worker']) {
    testWidgets('$stage timeout shows Arabic Retry clears busy and never writes a preview', (
      tester,
    ) async {
      final calls = <String>[];
      final contacts = Completer<List<Map<String, Object?>>>();
      final snapshot = Completer<List<ExistingEntityForDuplicate>>();
      final repository = _Repository(
        calls,
        pendingSnapshot: stage == 'snapshot' ? snapshot.future : null,
      );
      final worker = _ControlledWorker(calls);
      await _pumpPage(
        tester,
        repository: repository,
        channel: _ContactsChannel(calls, pending: stage == 'contacts' ? contacts.future : null),
        workerFactory: () => worker,
        timeouts: ImportTimeouts(
          contacts: stage == 'contacts'
              ? const Duration(milliseconds: 100)
              : const Duration(minutes: 3),
          snapshot: stage == 'snapshot'
              ? const Duration(milliseconds: 100)
              : const Duration(minutes: 3),
          analysis: stage == 'worker'
              ? const Duration(milliseconds: 100)
              : const Duration(minutes: 10),
        ),
      );
      await _beginDeviceImport(tester);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        find.text('انتهت مهلة تجهيز الاستيراد. لم يتم تغيير أي بيانات. اضغط إعادة المحاولة.'),
        findsOneWidget,
      );
      expect(find.text('إعادة المحاولة'), findsOneWidget);
      expect(find.byKey(_cancelKey), findsNothing);
      expect(find.text('اختر مصدراً محلياً'), findsOneWidget);
      expect(find.text('فتح إعدادات التطبيق'), findsNothing);
      expect(worker.isCancelled, isTrue);
      expect(repository.previewWrites, 0);
      if (stage == 'contacts') {
        expect(repository.snapshotReads, 0);
        expect(calls, <String>['permission', 'contacts']);
      }
      // Late platform/SQL completions cannot resurrect a timed-out operation.
      contacts.complete(const <Map<String, Object?>>[]);
      snapshot.complete(const <ExistingEntityForDuplicate>[]);
      await tester.pump();
      expect(repository.previewWrites, 0);
      await tester.tap(find.byKey(_retryKey));
      await tester.pump();
      expect(find.text('صلاحية جهات الاتصال'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('إلغاء')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      _pass('$stage timeout shows Arabic Retry clears busy and never writes a preview');
    });
  }

  testWidgets('Cancel during pending snapshot ignores late results and permits a fresh import', (
    tester,
  ) async {
    final calls = <String>[];
    final snapshot = Completer<List<ExistingEntityForDuplicate>>();
    final repository = _Repository(calls, pendingSnapshot: snapshot.future);
    final worker = _ControlledWorker(calls);
    await _pumpPage(
      tester,
      repository: repository,
      channel: _ContactsChannel(calls),
      workerFactory: () => worker,
    );
    await _beginDeviceImport(tester);
    expect(find.text('جارٍ قراءة لقطة التكرارات المحلية'), findsOneWidget);
    await tester.tap(find.byKey(_cancelKey));
    await tester.pump();
    snapshot.complete(const <ExistingEntityForDuplicate>[]);
    await tester.pump();
    expect(worker.analysisCalls, 0);
    expect(repository.previewWrites, 0);
    expect(find.text('اختر مصدراً محلياً'), findsOneWidget);
    await tester.tap(find.text('جهات اتصال الهاتف'));
    await tester.pump();
    expect(find.text('صلاحية جهات الاتصال'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('إلغاء')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposing the page cancels analysis and ignores late progress', (tester) async {
    final calls = <String>[];
    final repository = _Repository(calls);
    final worker = _ControlledWorker(calls);
    await _pumpPage(
      tester,
      repository: repository,
      channel: _ContactsChannel(calls),
      workerFactory: () => worker,
    );
    await _beginDeviceImport(tester);
    expect(worker.analysisCalls, 1);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    worker.emit(const ImportProgress(phase: 'deduplicate', processed: 1, total: 1));
    await tester.pump();
    expect(worker.isCancelled, isTrue);
    expect(repository.previewWrites, 0);
    expect(tester.takeException(), isNull);
  });

  for (final count in <int>[4333, 5000]) {
    testWidgets('empty DB $count skewed Arabic enables one tap Commit and LTR filename', (
      tester,
    ) async {
      final analysis = await tester.runAsync(
        () => ImportEngine.analyzeDeviceContacts(
          sourceLabel: 'جهات الاتصال.vcf',
          contacts: importFirstSkewedContacts(count),
          existing: const <ExistingEntityForDuplicate>[],
        ),
      );
      expect(analysis, isNotNull);
      final preview = analysis!;
      expect(preview.reviewCount, 0);
      expect(preview.createCount, count);
      expect(preview.postImportReviewCount, greaterThan(0));
      final repository = await _showPreview(tester, preview);
      final button = find.byKey(const ValueKey<String>('import-commit'));
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      expect(find.text('اعتماد الاستيراد'), findsOneWidget);
      expect(find.text('أكمل القرارات'), findsNothing);
      expect(find.text('قرار المستخدم مطلوب'), findsNothing);
      expect(find.widgetWithText(LtrText, 'جهات الاتصال.vcf'), findsOneWidget);
      expect(tester.widget<Text>(find.text('جهات الاتصال.vcf')).textDirection, TextDirection.ltr);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(repository.committedAnalysis, isNotNull);
      expect(repository.committedAnalysis!.createCount, count);
      expect(repository.committedAnalysis!.reviewCount, 0);
      expect(repository.committedAnalysis!.skipCount, 0);
      expect(tester.takeException(), isNull);
      _pass('empty DB $count skewed Arabic enables one tap Commit and LTR filename');
    });
  }

  testWidgets(
    'phone-only populated preview one tap Commit imports names and skips undecided phone duplicates',
    (tester) async {
      final analysis = await tester.runAsync(
        () => ImportEngine.analyzeDeviceContacts(
          sourceLabel: 'synthetic',
          existing: const <ExistingEntityForDuplicate>[
            ExistingEntityForDuplicate(
              id: 'existing',
              displayName: 'محمد عبدالله',
              normalizedName: 'محمد عبدالله',
              normalizedPhones: <String>['+967777123456'],
            ),
          ],
          contacts: const <DeviceContactInput>[
            DeviceContactInput(
              displayName: 'محمد عبدالله',
              phones: <ImportPhoneInput>[ImportPhoneInput(number: '+967733000001')],
            ),
            DeviceContactInput(
              displayName: 'محمد عبد الله',
              phones: <ImportPhoneInput>[ImportPhoneInput(number: '+967733000002')],
            ),
            DeviceContactInput(
              displayName: 'محمد صالح',
              phones: <ImportPhoneInput>[ImportPhoneInput(number: '+967733000003')],
            ),
            DeviceContactInput(
              displayName: 'مطابق',
              phones: <ImportPhoneInput>[ImportPhoneInput(number: '٠٠٩٦٧٧٧٧١٢٣٤٥٦')],
            ),
          ],
        ),
      );
      expect(analysis, isNotNull);
      final preview = analysis!;
      expect(preview.createCount, 3);
      expect(preview.reviewCount, 1);
      expect(preview.candidates.take(3).every((item) => item.matches.isEmpty), isTrue);
      final repository = await _showPreview(tester, preview);
      final button = find.byKey(const ValueKey<String>('import-commit'));
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      expect(find.text('أكمل القرارات'), findsNothing);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(repository.committedAnalysis!.createCount, 3);
      expect(repository.committedAnalysis!.skipCount, 1);
      expect(repository.committedAnalysis!.reviewCount, 0);
      expect(repository.committedAnalysis!.mergeCount, 0);
      expect(preview.reviewCount, 1);
      expect(tester.takeException(), isNull);
      _pass(
        'phone-only populated preview one tap Commit imports names and skips undecided phone duplicates',
      );
    },
  );

  for (final decision in <ImportDecision>[ImportDecision.merge, ImportDecision.overwrite]) {
    testWidgets('Commit enabled for explicit ${decision.name} without createNew rows', (
      tester,
    ) async {
      final preview = ImportAnalysis(
        sourceType: ImportSourceType.csv,
        sourceLabel: 'synthetic',
        elapsedMilliseconds: 0,
        candidates: <ImportCandidate>[
          ImportCandidate(
            candidateId: 'phone',
            row: const ImportContactRow(rowNumber: 1, displayName: 'مطابق'),
            classification: ImportClassification.exactPhone,
            decision: decision,
            matches: const <DuplicateMatch>[
              DuplicateMatch(
                existingEntityId: 'existing',
                existingDisplayName: 'اصطناعي',
                reason: DuplicateMatchReason.exactE164,
                confidenceScore: 1,
              ),
            ],
          ),
        ],
      );
      final repository = await _showPreview(tester, preview);
      final button = find.byKey(const ValueKey<String>('import-commit'));
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(repository.committedAnalysis!.candidates.single.decision, decision);
      expect(repository.committedAnalysis!.createCount, 0);
      expect(repository.committedAnalysis!.reviewCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Commit remains disabled when every row is skip or pending review', (tester) async {
    const preview = ImportAnalysis(
      sourceType: ImportSourceType.csv,
      sourceLabel: 'synthetic',
      elapsedMilliseconds: 0,
      candidates: <ImportCandidate>[
        ImportCandidate(
          candidateId: 'skip',
          row: ImportContactRow(rowNumber: 1, displayName: 'خدمة'),
          classification: ImportClassification.serviceCode,
          matches: <DuplicateMatch>[],
          decision: ImportDecision.skip,
        ),
        ImportCandidate(
          candidateId: 'phone',
          row: ImportContactRow(rowNumber: 2, displayName: 'مطابق'),
          classification: ImportClassification.exactPhone,
          matches: <DuplicateMatch>[],
        ),
      ],
    );
    final repository = await _showPreview(tester, preview);
    expect(
      tester.widget<FilledButton>(find.byKey(const ValueKey<String>('import-commit'))).onPressed,
      isNull,
    );
    expect(repository.committedAnalysis, isNull);
    expect(tester.takeException(), isNull);
  });
}
