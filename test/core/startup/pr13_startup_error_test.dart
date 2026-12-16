import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/dashboard/dashboard_decision_counts.dart';
import 'package:tawasul_pro/core/security/key_manager.dart';
import 'package:tawasul_pro/core/security/key_material.dart';
import 'package:tawasul_pro/core/startup/startup_failure.dart';
import 'package:tawasul_pro/core/storage/encrypted_database.dart';
import 'package:tawasul_pro/main.dart';

class _FakeKeyStore implements DatabaseKeyStore {
  final Future<String> Function(String databasePath) _loader;

  _FakeKeyStore(this._loader);

  @override
  Future<String> loadOrCreate({required String databasePath}) =>
      _loader(databasePath);
}

class _StubEncryptedDatabase extends EncryptedDatabase {
  final Future<String> Function(_StubEncryptedDatabase self) onOpen;
  final Future<bool> Function()? onHeader;
  bool _open = false;
  int closeCalls = 0;

  _StubEncryptedDatabase({required this.onOpen, this.onHeader})
      : super(keyStore: _FakeKeyStore((_) async => 'stub-key'));

  void markOpen() {
    _open = true;
  }

  @override
  bool get isOpen => _open;

  @override
  String get databasePath => '/stub/tawasul_pro.sqlite';

  @override
  Future<String> open() => onOpen(this);

  @override
  Future<bool> hasEncryptedFileHeader() async {
    final handler = onHeader;
    if (handler != null) {
      return handler();
    }
    return true;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _open = false;
  }
}

Widget _buildTestApp({
  Key? key,
  Future<StartupSnapshot> Function()? startup,
  EncryptedDatabase Function()? databaseFactory,
}) {
  return ProviderScope(
    key: key,
    retry: noStartupRetry,
    overrides: [
      if (startup != null) startupProvider.overrideWith((_) => startup()),
      if (databaseFactory != null)
        encryptedDatabaseFactoryProvider.overrideWithValue(databaseFactory),
      defaultCountryCodeProvider.overrideWith((_) async => '+967'),
      contactsProvider('').overrideWith((_) async => const []),
      dashboardDecisionCountsProvider.overrideWith(
        (_) async => const DashboardDecisionCounts(
          duplicates: 0,
          triage: 0,
          uncategorized: 0,
          noPhone: 0,
        ),
      ),
      dashboardContactCountProvider.overrideWith((_) async => 0),
      dashboardRecentContactsProvider.overrideWith((_) async => const []),
      archivedContactsProvider.overrideWith((_) async => const []),
      tagsProvider.overrideWith((_) async => const []),
      lifeDomainsProvider.overrideWith((_) async => const []),
      timelineEventsProvider.overrideWith((_) async => const []),
    ],
    child: const TawasulApp(),
  );
}

final _asciiTokenPattern = RegExp(r'[\x21-\x7E]+');
final _forbiddenPattern = RegExp(
  r'Exception|Error|/data/|package:|file://|SecretKey|abc123|tawasul_pro|sqlite|TAWASUL|#[0-9]+',
);

void _assertOnlyAllowedAsciiCode(WidgetTester tester, String allowedCode) {
  final textAsciiTokens = <String>[];
  for (final widget in tester.widgetList<Text>(find.byType(Text))) {
    final content = widget.data ?? widget.textSpan?.toPlainText() ?? '';
    expect(content, isNot(matches(_forbiddenPattern)));
    for (final match in _asciiTokenPattern.allMatches(content)) {
      textAsciiTokens.add(match.group(0)!);
    }
  }
  expect(textAsciiTokens, <String>[allowedCode]);

  for (final element in find.byType(RichText).evaluate()) {
    final isIcon = find
        .ancestor(of: find.byElementPredicate((e) => e == element), matching: find.byType(Icon))
        .evaluate()
        .isNotEmpty;
    if (isIcon) {
      continue;
    }
    final richText = element.widget as RichText;
    final content = richText.text.toPlainText();
    expect(content, isNot(matches(_forbiddenPattern)));
    for (final match in _asciiTokenPattern.allMatches(content)) {
      expect(match.group(0), allowedCode);
    }
  }
}

void main() {
  sqfliteFfiInit();

  testWidgets(
    'StartupError renders Arabic UI and only the S1-S7 stage code as ASCII',
    (tester) async {
      expect(
        StartupStage.values.map((stage) => stage.code).toList(),
        <String>['S1', 'S2', 'S3', 'S4', 'S5', 'S6', 'S7'],
      );

      for (final stage in StartupStage.values) {
        final secretCause = Exception(
          'SecretKey=abc123 /data/user/0/com.tawasulpro.tawasul_pro/databases/tawasul_pro.sqlite '
          'package:tawasul_pro/main.dart #0 main (file:///main.dart:1:1) StateError',
        );
        final failure = StartupFailure(stage, secretCause);
        expect(failure.toString(), 'StartupFailure(${stage.code})');
        expect(failure.toString(), isNot(contains('SecretKey')));

        await tester.pumpWidget(
          _buildTestApp(
            key: ValueKey<String>('stage-${stage.code}'),
            startup: () async => throw failure,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(StartupError), findsOneWidget);
        expect(find.text('تواصل'), findsOneWidget);
        expect(find.text('TAWASUL PRO'), findsNothing);
        expect(find.text('تعذر فتح المخزن المحلي بأمان'), findsOneWidget);
        expect(find.textContaining('بياناتك محفوظة'), findsOneWidget);
        expect(find.text(stage.code), findsOneWidget);
        expect(find.text(stage.arabicCategory), findsOneWidget);
        expect(find.text('إعادة المحاولة'), findsOneWidget);
        expect(find.text('نسخ الرمز'), findsOneWidget);
        _assertOnlyAllowedAsciiCode(tester, stage.code);
      }

      // Even under an English locale or unwrapped error, keep the error screen
      // strictly Arabic with only the safe stage code as ASCII.
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey<String>('english-locale-unwrapped'),
          locale: const Locale('en'),
          home: StartupError(
            error: StateError('raw /data/user/0/secret Exception'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('تواصل'), findsOneWidget);
      expect(find.text('S5'), findsOneWidget);
      _assertOnlyAllowedAsciiCode(tester, 'S5');

      // ignore: avoid_print
      print('PR13_TEST_PASS startup_stages_and_no_english');
    },
  );

  testWidgets('Copy code writes only the safe stage code to the clipboard', (tester) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.clipboard, (call) async {
      if (call.method == 'Clipboard.setData') {
        final Object? rawArgs = call.arguments;
        if (rawArgs is Map<Object?, Object?>) {
          final Object? text = rawArgs['text'];
          if (text is String) {
            copiedText = text;
          }
        }
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.clipboard, null);
    });

    for (final stage in <StartupStage>[StartupStage.key, StartupStage.dbPath]) {
      copiedText = null;
      await tester.pumpWidget(
        _buildTestApp(
          key: ValueKey<String>('copy-${stage.code}'),
          startup: () async => throw StartupFailure(
            stage,
            Exception('DO_NOT_COPY_KEY /data/secret/tawasul_pro.sqlite'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('نسخ الرمز'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(copiedText, stage.code);
      expect(find.text('تم نسخ رمز المرحلة'), findsOneWidget);
      _assertOnlyAllowedAsciiCode(tester, stage.code);
    }

    // ignore: avoid_print
    print('PR13_TEST_PASS startup_copy_code');
  });

  testWidgets('Retry invalidates startup providers, closes leaked handles, and re-runs startup', (tester) async {
    var openAttempts = 0;
    final created = <_StubEncryptedDatabase>[];

    await tester.pumpWidget(
      _buildTestApp(
        key: const ValueKey<String>('retry-provider-pipeline'),
        databaseFactory: () {
          openAttempts++;
          final attempt = openAttempts;
          final stub = _StubEncryptedDatabase(
            onOpen: (self) async {
              self.markOpen();
              if (attempt == 1) {
                throw StartupFailure(
                  StartupStage.schema,
                  StateError('schema boom /data/secret'),
                );
              }
              return self.databasePath;
            },
          );
          created.add(stub);
          return stub;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(openAttempts, 1);
    expect(created.single.isOpen, isFalse);
    expect(created.single.closeCalls, greaterThanOrEqualTo(1));
    expect(find.byType(StartupError), findsOneWidget);
    expect(find.text('S6'), findsOneWidget);

    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();

    expect(openAttempts, 2);
    expect(find.byType(StartupError), findsNothing);
    expect(find.byType(AppShell), findsOneWidget);
    expect(find.text('التواصل الذكي'), findsOneWidget);

    // Also verify Retry when startup fails at S7 (header check).
    var headerAttempts = 0;
    await tester.pumpWidget(
      _buildTestApp(
        key: const ValueKey<String>('retry-header-stage'),
        databaseFactory: () {
          return _StubEncryptedDatabase(
            onOpen: (self) async {
              self.markOpen();
              return self.databasePath;
            },
            onHeader: () async {
              headerAttempts++;
              if (headerAttempts == 1) {
                throw const FileSystemException('cannot read header');
              }
              return true;
            },
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(headerAttempts, 1);
    expect(find.byType(StartupError), findsOneWidget);
    expect(find.text('S7'), findsOneWidget);

    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();

    expect(headerAttempts, 2);
    expect(find.byType(AppShell), findsOneWidget);

    // ignore: avoid_print
    print('PR13_TEST_PASS startup_retry_reruns');
  });

  test('EncryptedDatabase maps S1-S6 stages, closes handle on post-open failure, and preserves DB file', () async {
    final directory = await Directory.systemTemp.createTemp('tawasul_pr13_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    Future<Database> openFfi(
      String databasePath, {
      required String password,
      required int version,
      required Future<void> Function(Database database) onConfigure,
      required Future<void> Function(Database database, int version) onCreate,
      required Future<void> Function(
        Database database,
        int oldVersion,
        int newVersion,
      ) onUpgrade,
    }) {
      return databaseFactoryFfi.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: version,
          onConfigure: onConfigure,
          onCreate: onCreate,
          onUpgrade: onUpgrade,
        ),
      );
    }

    Future<void> expectStageFailure(
      EncryptedDatabase store,
      StartupStage expected,
    ) async {
      await expectLater(
        store.open(),
        throwsA(
          isA<StartupFailure>().having((failure) => failure.stage, 'stage', expected),
        ),
      );
      expect(store.isOpen, isFalse);
    }

    await expectStageFailure(
      EncryptedDatabase(
        getDatabasesPath: () async => throw const FileSystemException('no dir'),
        keyStore: _FakeKeyStore((_) async => 'unused'),
        openDatabase: openFfi,
      ),
      StartupStage.dbPath,
    );

    await expectStageFailure(
      EncryptedDatabase(
        getDatabasesPath: () async => directory.path,
        checkRestoreMarkers: (_) async => throw StateError('marker error'),
        keyStore: _FakeKeyStore((_) async => 'unused'),
        openDatabase: openFfi,
      ),
      StartupStage.restoreMarkers,
    );

    await expectStageFailure(
      EncryptedDatabase(
        getDatabasesPath: () async => directory.path,
        keyStore: _FakeKeyStore((_) async => throw const DatabaseKeyUnavailableException()),
        openDatabase: openFfi,
      ),
      StartupStage.key,
    );

    await expectStageFailure(
      EncryptedDatabase(
        getDatabasesPath: () async => directory.path,
        keyStore: _FakeKeyStore((_) async => 'k'),
        applyPendingRestore: (_, _) async => throw StateError('restore error'),
        openDatabase: openFfi,
      ),
      StartupStage.pendingRestore,
    );

    await expectStageFailure(
      EncryptedDatabase(
        getDatabasesPath: () async => directory.path,
        keyStore: _FakeKeyStore((_) async => 'k'),
        openDatabase: (
          String databasePath, {
          required String password,
          required int version,
          required Future<void> Function(Database database) onConfigure,
          required Future<void> Function(Database database, int version) onCreate,
          required Future<void> Function(
            Database database,
            int oldVersion,
            int newVersion,
          ) onUpgrade,
        }) async {
          throw StateError('open failed');
        },
      ),
      StartupStage.open,
    );

    // Seed a real database file, then fail during S6 after the handle is assigned.
    final dbFile = File(path.join(directory.path, EncryptedDatabase.fileName));
    Database? openedHandle;
    final store = EncryptedDatabase(
      getDatabasesPath: () async => directory.path,
      keyStore: _FakeKeyStore((_) async => 'k'),
      openDatabase: (
        String databasePath, {
        required String password,
        required int version,
        required Future<void> Function(Database database) onConfigure,
        required Future<void> Function(Database database, int version) onCreate,
        required Future<void> Function(
          Database database,
          int oldVersion,
          int newVersion,
        ) onUpgrade,
      }) async {
        final db = await databaseFactoryFfi.openDatabase(databasePath);
        await db.execute('CREATE TABLE IF NOT EXISTS probe (id INTEGER PRIMARY KEY)');
        await db.insert('probe', <String, Object?>{'id': 42});
        openedHandle = db;
        return db;
      },
      initializeSchema: (_) async => throw StateError('schema init failed'),
    );

    final container = ProviderContainer(
      retry: noStartupRetry,
      overrides: [
        encryptedDatabaseFactoryProvider.overrideWithValue(() => store),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(startupProvider, (_, _) {});
    addTearDown(subscription.close);

    await expectLater(
      container.read(startupProvider.future),
      throwsA(isA<Object>()),
    );
    final errorState = container.read(startupProvider).asError;
    expect(errorState, isNotNull);
    expect(errorState!.error, isA<StartupFailure>());
    expect((errorState.error as StartupFailure).stage, StartupStage.schema);

    expect(openedHandle, isNotNull);
    expect(openedHandle!.isOpen, isFalse);
    expect(store.isOpen, isFalse);
    expect(() => store.database, throwsStateError);
    expect(await dbFile.exists(), isTrue);
    expect(await dbFile.length(), greaterThan(0));

    // Confirm the stored row survived the failed startup untouched.
    final verifyDb = await databaseFactoryFfi.openDatabase(dbFile.path);
    addTearDown(verifyDb.close);
    final rows = await verifyDb.query('probe');
    expect(rows, hasLength(1));
    expect(rows.single['id'], 42);

    // Confirm resolveStartupStage handles unwrapped key exceptions safely.
    expect(resolveStartupStage(const DatabaseKeyUnavailableException()), StartupStage.key);
    expect(resolveStartupStage(const InvalidKeyMaterialException()), StartupStage.key);
    expect(resolveStartupStage(Exception('other')), StartupStage.open);

    // ignore: avoid_print
    print('PR13_TEST_PASS startup_stage_mapping_and_disposal');
  });
}
