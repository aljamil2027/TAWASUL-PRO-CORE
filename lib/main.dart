import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/dashboard_page.dart';
import 'app/events_page.dart';
import 'app/settings_page.dart';
import 'core/app_providers.dart';
import 'core/ui/app_copy.dart';
import 'features/contacts/presentation/contacts_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: TawasulApp()));
}

final startupProvider = FutureProvider<StartupSnapshot>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  return StartupSnapshot(
    databasePath: database.databasePath,
    encryptedHeader: await database.hasEncryptedFileHeader(),
  );
});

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
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F766E),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
          filled: true,
        ),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF5EEAD4),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
          filled: true,
        ),
      ),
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
      error: (error, _) => StartupError(error: error),
      data: (snapshot) => AppShell(
        snapshot: snapshot,
        onLanguageChanged: onLanguageChanged,
      ),
    );
  }
}

class StartupError extends StatelessWidget {
  final Object error;

  const StartupError({required this.error, super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('TAWASUL PRO')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Icon(Icons.lock_outline, size: 56),
            const SizedBox(height: 16),
            Text(
              tr(context, 'تعذر فتح المخزن المحلي بأمان', 'The secure local store could not be opened'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'تعذّر إكمال العملية. حاول مرة أخرى.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            Text(
              tr(
                context,
                'لم يتم إنشاء مفتاح بديل تلقائياً حتى لا تظهر قاعدة بيانات فارغة مكان بياناتك.',
                'A replacement key was not generated, so an existing database cannot be silently replaced by an empty one.',
              ),
              textAlign: TextAlign.center,
            ),
          ],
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
