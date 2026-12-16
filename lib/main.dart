import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/dashboard_page.dart';
import 'app/events_page.dart';
import 'app/settings_page.dart';
import 'core/app_providers.dart';
import 'core/startup/startup_failure.dart';
import 'core/storage/encrypted_database.dart';
import 'core/theme/app_tokens.dart';
import 'core/ui/app_copy.dart';
import 'core/ui/ltr_text.dart';
import 'features/contacts/presentation/contacts_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: TawasulApp()));
}

final startupProvider = FutureProvider<StartupSnapshot>(
  (ref) async {
    final databaseState = ref.watch(encryptedDatabaseProvider);
    if (databaseState.isLoading) {
      return Completer<StartupSnapshot>().future;
    }
    final EncryptedDatabase database;
    switch (databaseState) {
      case AsyncData<EncryptedDatabase>(:final value):
        database = value;
      case AsyncError<EncryptedDatabase>(:final error, :final stackTrace):
        Error.throwWithStackTrace(error, stackTrace);
      case AsyncLoading<EncryptedDatabase>():
        return Completer<StartupSnapshot>().future;
    }
    final encryptedHeader = await runStartupStage<bool>(
      StartupStage.header,
      database.hasEncryptedFileHeader,
    );
    return StartupSnapshot(
      databasePath: database.databasePath,
      encryptedHeader: encryptedHeader,
    );
  },
  retry: noStartupRetry,
);

class StartupSnapshot {
  final String databasePath;
  final bool encryptedHeader;

  const StartupSnapshot({
    required this.databasePath,
    required this.encryptedHeader,
  });
}

class TawasulApp extends StatefulWidget {
  const TawasulApp({super.key});

  @override
  State<TawasulApp> createState() => _TawasulAppState();
}

class _TawasulAppState extends State<TawasulApp> {
  Locale _locale = const Locale('ar');

  void _changeLocale(Locale locale) {
    setState(() {
      _locale = locale;
    });
  }

  @override
  Widget build(BuildContext context) {
    final arabic = _locale.languageCode == 'ar';
    return MaterialApp(
      title: 'تواصل برو',
      debugShowCheckedModeBanner: false,
      locale: _locale,
      supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTokens.theme(Brightness.light),
      darkTheme: AppTokens.theme(Brightness.dark),
      themeMode: ThemeMode.system,
      builder: (context, child) => Directionality(
        textDirection: arabic ? TextDirection.rtl : TextDirection.ltr,
        child: child ?? const SizedBox.shrink(),
      ),
      home: StartupGate(onLanguageChanged: _changeLocale),
    );
  }
}

class StartupGate extends ConsumerWidget {
  final ValueChanged<Locale> onLanguageChanged;

  const StartupGate({required this.onLanguageChanged, super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final startup = ref.watch(startupProvider);
    return startup.when(
      skipLoadingOnRefresh: false,
      loading: () => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(tr(context, 'جارٍ تجهيز مخزن TAWASUL PRO الآمن', 'Preparing the secure TAWASUL PRO store')),
            ],
          ),
        ),
      ),
      error: (error, _) => StartupError(
        error: error,
        onRetry: () {
          ref.invalidate(encryptedDatabaseProvider);
          ref.invalidate(startupProvider);
        },
      ),
      data: (snapshot) => AppShell(
        snapshot: snapshot,
        onLanguageChanged: onLanguageChanged,
      ),
    );
  }
}

class StartupError extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;

  const StartupError({required this.error, this.onRetry, super.key});

  Future<void> _copyCode(BuildContext context, String code) async {
    try {
      await Clipboard.setData(ClipboardData(text: code));
    } catch (_) {
      return;
    }
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('تم نسخ رمز المرحلة')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stage = resolveStartupStage(error);
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('تواصل')),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Icon(
                      Icons.lock_outline,
                      size: 56,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'تعذر فتح المخزن المحلي بأمان',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'بياناتك محفوظة ولم يتم المساس بها أو حذفها، ولم يتم إنشاء مفتاح بديل تلقائياً حتى لا تظهر قاعدة بيانات فارغة مكان بياناتك',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        child: Column(
                          children: <Widget>[
                            Text(
                              'رمز المرحلة',
                              style: theme.textTheme.labelMedium,
                            ),
                            const SizedBox(height: 4),
                            LtrText(
                              stage.code,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              stage.arabicCategory,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh),
                      label: const Text('إعادة المحاولة'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_copyCode(context, stage.code)),
                      icon: const Icon(Icons.copy_outlined),
                      label: const Text('نسخ الرمز'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  final StartupSnapshot snapshot;
  final ValueChanged<Locale> onLanguageChanged;

  const AppShell({
    required this.snapshot,
    required this.onLanguageChanged,
    super.key,
  });

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _selectedIndex = 0;
  String _contactsQuery = '';
  bool _showArchived = false;
  bool _contactsOpened = false;

  void _openContacts([String query = '']) {
    setState(() {
      _contactsQuery = query;
      _showArchived = false;
      _selectedIndex = 1;
      _contactsOpened = true;
    });
  }

  void _openArchive() {
    setState(() {
      _contactsQuery = '';
      _showArchived = true;
      _selectedIndex = 1;
      _contactsOpened = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      DashboardPage(
        onOpenContacts: _openContacts,
        onOpenArchive: _openArchive,
      ),
      if (_contactsOpened) ContactsPage(
        key: ValueKey<String>('$_contactsQuery-$_showArchived'),
        initialQuery: _contactsQuery,
        showArchived: _showArchived,
      ) else const SizedBox.shrink(),
      const EventsPage(),
      SettingsPage(
        encryptedHeader: widget.snapshot.encryptedHeader,
        onLanguageChanged: widget.onLanguageChanged,
      ),
    ];

    return Scaffold(
      body: IndexedStack(index: _selectedIndex, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
          setState(() {
            _selectedIndex = index;
            if (index == 1) _contactsOpened = true;
          });
        },
        destinations: <NavigationDestination>[
          NavigationDestination(
            icon: const Icon(Icons.dashboard_outlined),
            selectedIcon: const Icon(Icons.dashboard),
            label: tr(context, 'الرئيسية', 'Home'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.people_outline),
            selectedIcon: const Icon(Icons.people),
            label: tr(context, 'جهات الاتصال', 'Contacts'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.timeline_outlined),
            selectedIcon: const Icon(Icons.timeline),
            label: tr(context, 'السجل', 'Timeline'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings),
            label: tr(context, 'الإعدادات', 'Settings'),
          ),
        ],
      ),
    );
  }
}
