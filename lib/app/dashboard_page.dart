import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_providers.dart';
import '../core/theme/app_tokens.dart';
import '../core/ui/app_copy.dart';
import '../core/ui/contact_initial.dart';
import '../features/contacts/domain/contact.dart';
import '../features/contacts/presentation/duplicate_intelligence_page.dart';

class DashboardPage extends ConsumerWidget {
  final ValueChanged<String> onOpenContacts;
  final VoidCallback onOpenArchive;

  const DashboardPage({
    required this.onOpenContacts,
    required this.onOpenArchive,
    super.key,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(dashboardContactCountProvider);
    final decisions = ref.watch(dashboardDecisionCountsProvider);
    final recent = ref.watch(dashboardRecentContactsProvider);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppTokens.primary,
        foregroundColor: Colors.white,
        title: Text(tr(context, 'لوحة التحكم', 'Dashboard')),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(dashboardContactCountProvider);
          ref.invalidate(dashboardDecisionCountsProvider);
          ref.invalidate(dashboardRecentContactsProvider);
          await Future.wait<Object>(<Future<Object>>[
            ref.read(dashboardContactCountProvider.future),
            ref.read(dashboardRecentContactsProvider.future),
          ]);
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: <Widget>[
            Text(
              'التواصل الذكي',
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 4),
            Text(
              tr(
                context,
                'مساحتك الخاصة لإدارة الأشخاص والعلاقات من جهازك أولاً.',
                'Your private space for managing people and relationships locally first.',
              ),
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 20),
            _SearchCard(onSubmitted: onOpenContacts),
            const SizedBox(height: 16),
            count.when(
              loading: () => const _SummaryCard.loading(),
              error: (error, _) => _SummaryCard.error(error: error),
              data: (value) => _SummaryCard(count: value),
            ),
            const SizedBox(height: 16),
            const _SectionHeader(title: 'يحتاج قرارك'),
            const SizedBox(height: 8),
            decisions.when(
              loading: () => const Card(child: LinearProgressIndicator()),
              error: (error, _) => _InlineError(error: error),
              data: (value) => Card(child: Column(children: <Widget>[
                ListTile(title: const Text('تكرارات من الاستيراد'), trailing: Text('${value.duplicates}')),
                ListTile(title: const Text('أرقام للمراجعة'), trailing: Text('${value.triage}')),
                ListTile(title: const Text('غير مصنف'), trailing: Text('${value.uncategorized}')),
                ListTile(title: const Text('بدون رقم'), trailing: Text('${value.noPhone}')),
                ListTile(
                  title: const Text('فحص التكرارات'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(builder: (_) => const DuplicateIntelligencePage()),
                  ),
                ),
              ])),
            ),
            const SizedBox(height: 16),
            _SectionHeader(title: tr(context, 'اختصارات أساسية', 'Essential shortcuts')),
            const SizedBox(height: 8),
            _QuickActions(
              onOpenContacts: onOpenContacts,
              onOpenArchive: onOpenArchive,
            ),
            const SizedBox(height: 20),
            _SectionHeader(title: tr(context, 'آخر التحديثات', 'Latest updates')),
            const SizedBox(height: 8),
            recent.when(
              loading: () => const Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
              error: (error, _) => _InlineError(error: error),
              data: (items) => _RecentContacts(
                contacts: items,
                onOpenContacts: onOpenContacts,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                leading: Icon(
                  Icons.lock_outline,
                  color: Theme.of(context).colorScheme.primary,
                ),
                title: Text(tr(context, 'الحماية محلية', 'Protection is local')),
                subtitle: Text(
                  '${tr(context, 'قاعدة البيانات', 'Database')}: ${tr(context, 'مشفرة محلياً', 'encrypted locally')}  •  ${tr(context, 'تعمل دون إنترنت', 'Works offline')}',
                ),
              ),
            ),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.event_note_outlined),
                title: Text(tr(context, 'سجل الأحداث', 'Activity timeline')),
                subtitle: Text(
                  tr(
                    context,
                    'يُعرض هنا كل تغيير أو تواصل مؤكد من سجل الهوية.',
                    'Confirmed identity changes and communications appear in Timeline.',
                  ),
                ),
                onTap: () {},
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchCard extends StatefulWidget {
  final ValueChanged<String> onSubmitted;

  const _SearchCard({required this.onSubmitted});

  @override
  State<_SearchCard> createState() => _SearchCardState();
}

class _SearchCardState extends State<_SearchCard> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: _controller,
          textInputAction: TextInputAction.search,
          onSubmitted: widget.onSubmitted,
          decoration: InputDecoration(
            labelText: tr(context, 'ابحث في جهات الاتصال', 'Search contacts'),
            hintText: tr(context, 'الاسم أو رقم الهاتف أو الجهة', 'Name, phone, or organization'),
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              tooltip: tr(context, 'فتح جهات الاتصال', 'Open contacts'),
              onPressed: () => widget.onSubmitted(_controller.text),
              icon: const Icon(Icons.arrow_forward),
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final int? count;
  final Object? error;
  final bool loading;

  const _SummaryCard({required this.count})
      : error = null,
        loading = false;

  const _SummaryCard.loading()
      : count = null,
        error = null,
        loading = true;

  const _SummaryCard.error({required this.error})
      : count = null,
        loading = false;

  @override
  Widget build(BuildContext context) {
    final value = loading
        ? '…'
        : error == null
            ? '${count ?? 0}'
            : '—';
    return Card(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: <Widget>[
            CircleAvatar(
              radius: 28,
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
              child: const Icon(Icons.people_alt_outlined),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    tr(context, 'جهات الاتصال', 'Contacts'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    error == null
                        ? tr(context, 'سجلات محفوظة على جهازك', 'Records saved on this device')
                        : tr(context, 'تعذر تحميل السجلات', 'Could not load records'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            Text(
              value,
              style: Theme.of(context).textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  final ValueChanged<String> onOpenContacts;
  final VoidCallback onOpenArchive;

  const _QuickActions({
    required this.onOpenContacts,
    required this.onOpenArchive,
  });

  @override
  Widget build(BuildContext context) {
    final actions = <Widget>[
      _QuickAction(
        icon: Icons.person_add_alt_1,
        label: tr(context, 'إضافة شخص', 'Add person'),
        onTap: () => onOpenContacts(''),
      ),
      _QuickAction(
        icon: Icons.manage_search,
        label: tr(context, 'استعراض الكل', 'Browse all'),
        onTap: () => onOpenContacts(''),
      ),
      _QuickAction(
        icon: Icons.category_outlined,
        label: tr(context, 'التصنيفات', 'Categories'),
        onTap: () => onOpenContacts(''),
      ),
      _QuickAction(
        icon: Icons.archive_outlined,
        label: tr(context, 'الأرشيف', 'Archive'),
        onTap: onOpenArchive,
      ),
    ];
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 1.8,
      children: actions,
    );
  }
}

class _QuickAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: <Widget>[
              Icon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(child: Text(label, style: Theme.of(context).textTheme.labelLarge)),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentContacts extends StatelessWidget {
  final List<Contact> contacts;
  final ValueChanged<String> onOpenContacts;

  const _RecentContacts({required this.contacts, required this.onOpenContacts});

  @override
  Widget build(BuildContext context) {
    if (contacts.isEmpty) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.inbox_outlined),
          title: Text(tr(context, 'لا توجد تحديثات بعد', 'No updates yet')),
          subtitle: Text(
            tr(context, 'أضف أول جهة اتصال لتظهر هنا.', 'Add your first contact to see it here.'),
          ),
          onTap: () => onOpenContacts(''),
        ),
      );
    }
    return Card(
      child: Column(
        children: <Widget>[
          for (var index = 0; index < contacts.length; index++) ...<Widget>[
            ListTile(
              leading: _ContactAvatar(contact: contacts[index]),
              title: Text(contacts[index].displayName),
              onTap: () => onOpenContacts(contacts[index].displayName),
            ),
            if (index < contacts.length - 1) const Divider(height: 1),
          ],
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
    );
  }
}

class _InlineError extends StatelessWidget {
  final Object error;

  const _InlineError({required this.error});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
        title: Text(tr(context, 'تعذر تحميل البيانات', 'Could not load data')),
        subtitle: Text('تعذّر إكمال العملية. حاول مرة أخرى.'),
      ),
    );
  }
}

class _ContactAvatar extends StatelessWidget {
  final Contact contact;

  const _ContactAvatar({required this.contact});

  @override
  Widget build(BuildContext context) {
    return CircleAvatar(child: ContactInitial(contact.displayName));
  }
}
