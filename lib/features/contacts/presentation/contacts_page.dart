import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/ui/app_copy.dart';
import '../../../core/ui/ltr_text.dart';
import '../../import/presentation/import_page.dart';
import '../domain/contact.dart';
import 'contact_detail_page.dart';
import 'contact_form_page.dart';

class ContactsPage extends ConsumerStatefulWidget {
  final String initialQuery;
  final bool showArchived;

  const ContactsPage({
    this.initialQuery = '',
    this.showArchived = false,
    super.key,
  });

  @override
  ConsumerState<ContactsPage> createState() => _ContactsPageState();
}

class _ContactsPageState extends ConsumerState<ContactsPage> {
  late final TextEditingController _searchController;
  late String _query;
  late bool _showArchived;
  bool _withoutPhone = false;
  TrustLevel? _trustFilter;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery;
    _showArchived = widget.showArchived;
    _searchController = TextEditingController(text: _query);
  }

  @override
  void didUpdateWidget(covariant ContactsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showArchived != widget.showArchived) {
      _showArchived = widget.showArchived;
    }
    if (oldWidget.initialQuery != widget.initialQuery && widget.initialQuery != _query) {
      _query = widget.initialQuery;
      _searchController.text = _query;
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _openForm([Contact? contact]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => ContactFormPage(contact: contact)),
    );
    if (saved == true && mounted) {
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr(context, 'تم حفظ جهة الاتصال', 'Contact saved'))),
      );
    }
  }

  Future<void> _openDetail(Contact contact) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => ContactDetailPage(contact: contact)),
    );
    if (mounted) {
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
    }
  }

  Future<void> _archiveOrRestore(Contact contact) async {
    final repository = await ref.read(contactsRepositoryProvider.future);
    if (contact.isArchived) {
      await repository.restore(contact.id);
    } else {
      await repository.archive(contact.id);
    }
    ref.invalidate(contactsProvider);
    ref.invalidate(dashboardContactCountProvider);
    ref.invalidate(dashboardRecentContactsProvider);
    ref.invalidate(archivedContactsProvider);
    ref.invalidate(timelineEventsProvider);
  }

  void _setQuery(String value) {
    setState(() => _query = value.trim());
  }

  @override
  Widget build(BuildContext context) {
    final contacts = _showArchived
        ? ref.watch(archivedContactsProvider)
        : ref.watch(contactsProvider(_query));
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _showArchived
              ? tr(context, 'الأرشيف', 'Archive')
              : tr(context, 'جهات الاتصال', 'Contacts'),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: tr(context, 'استيراد وتنظيف', 'Import and clean'),
            icon: const Icon(Icons.file_download_outlined),
            onPressed: () async {
              await Navigator.of(context).push<void>(
                MaterialPageRoute<void>(builder: (_) => const ImportPage()),
              );
              if (mounted) {
                ref.invalidate(contactsProvider);
                ref.invalidate(dashboardContactCountProvider);
                ref.invalidate(dashboardRecentContactsProvider);
                ref.invalidate(archivedContactsProvider);
                ref.invalidate(timelineEventsProvider);
              }
            },
          ),
          PopupMenuButton<_ContactFilter>(
            tooltip: tr(context, 'تصفية وفرز', 'Filter and sort'),
            icon: const Icon(Icons.tune),
            onSelected: (filter) {
              setState(() {
                _withoutPhone = filter == _ContactFilter.withoutPhone;
                switch (filter) {
                  case _ContactFilter.withoutPhone:
                  case _ContactFilter.all:
                    _showArchived = false;
                    _trustFilter = null;
                  case _ContactFilter.archived:
                    _showArchived = true;
                    _trustFilter = null;
                  case _ContactFilter.trusted:
                    _showArchived = false;
                    _trustFilter = TrustLevel.trusted;
                  case _ContactFilter.needsFollowUp:
                    _showArchived = false;
                    _trustFilter = TrustLevel.needsFollowUp;
                }
              });
            },
            itemBuilder: (context) => <PopupMenuEntry<_ContactFilter>>[
              const PopupMenuItem(value: _ContactFilter.withoutPhone, child: Text('بدون رقم')),
              PopupMenuItem(value: _ContactFilter.all, child: Text(tr(context, 'النشطة', 'Active'))),
              PopupMenuItem(value: _ContactFilter.archived, child: Text(tr(context, 'المؤرشفة', 'Archived'))),
              PopupMenuItem(value: _ContactFilter.trusted, child: Text(tr(context, 'الموثوقة', 'Trusted'))),
              PopupMenuItem(value: _ContactFilter.needsFollowUp, child: Text(tr(context, 'تحتاج متابعة', 'Needs follow-up'))),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(),
        icon: const Icon(Icons.add),
        label: Text(tr(context, 'إضافة', 'Add')),
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: TextField(
              controller: _searchController,
              onChanged: _setQuery,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                labelText: tr(context, 'بحث بالاسم أو الهاتف', 'Search by name or phone'),
                hintText: tr(context, 'اكتب للبحث الفوري', 'Type to search instantly'),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: tr(context, 'مسح البحث', 'Clear search'),
                        onPressed: () {
                          _searchController.clear();
                          _setQuery('');
                        },
                        icon: const Icon(Icons.clear),
                      ),
              ),
            ),
          ),
          Expanded(
            child: contacts.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => _ErrorState(error: error, onRetry: () {
                ref.invalidate(contactsProvider);
                ref.invalidate(dashboardContactCountProvider);
                ref.invalidate(dashboardRecentContactsProvider);
                ref.invalidate(archivedContactsProvider);
              }),
              data: (items) {
                final filtered = items
                    .where((item) => !_withoutPhone || item.phones.isEmpty)
                    .where((item) => _trustFilter == null || item.trustLevel == _trustFilter)
                    .where((item) =>
                        !_showArchived ||
                        _query.isEmpty ||
                        item.displayName.contains(_query) ||
                        item.notes.contains(_query))
                    .toList(growable: false);
                return _ContactsList(
                  contacts: filtered,
                  onOpen: _openDetail,
                  onEdit: _openForm,
                  onArchive: _archiveOrRestore,
                  emptyMessage: _query.isNotEmpty
                      ? 'لا توجد نتائج مطابقة للبحث'
                      : _showArchived
                          ? 'لا توجد جهات مؤرشفة'
                          : _withoutPhone
                              ? 'لا توجد جهات بدون رقم'
                              : _trustFilter == TrustLevel.trusted
                                  ? 'لا توجد جهات موثوقة'
                                  : _trustFilter == TrustLevel.needsFollowUp
                                      ? 'لا توجد جهات بحاجة إلى متابعة'
                                      : 'لا توجد جهات اتصال بعد',
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

enum _ContactFilter { withoutPhone, all, archived, trusted, needsFollowUp }

class _ContactsList extends StatelessWidget {
  final List<Contact> contacts;
  final ValueChanged<Contact> onOpen;
  final ValueChanged<Contact> onEdit;
  final ValueChanged<Contact> onArchive;
  final String emptyMessage;

  const _ContactsList({
    required this.contacts,
    required this.onOpen,
    required this.onEdit,
    required this.onArchive,
    required this.emptyMessage,
  });

  @override
  Widget build(BuildContext context) {
    if (contacts.isEmpty) {
      return _EmptyContacts(message: emptyMessage);
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 128 + MediaQuery.paddingOf(context).bottom),
      itemCount: contacts.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final contact = contacts[index];
        return Card(
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            leading: _ContactAvatar(contact: contact),
            title: Row(
              children: <Widget>[
                Expanded(child: Text(contact.displayName)),
                if (contact.trustLevel != TrustLevel.unknown) Flexible(child: _TrustChip(level: contact.trustLevel)),
              ],
            ),
            subtitle: _ContactSubtitle(contact: contact),
            onTap: () => onOpen(contact),
            trailing: PopupMenuButton<String>(
              tooltip: tr(context, 'خيارات', 'Options'),
              onSelected: (value) {
                if (value == 'edit') {
                  onEdit(contact);
                } else if (value == 'archive') {
                  onArchive(contact);
                }
              },
              itemBuilder: (context) => <PopupMenuEntry<String>>[
                PopupMenuItem(value: 'edit', child: Text(tr(context, 'تعديل', 'Edit'))),
                PopupMenuItem(
                  value: 'archive',
                  child: Text(contact.isArchived
                      ? tr(context, 'استعادة', 'Restore')
                      : tr(context, 'نقل إلى الأرشيف', 'Archive')),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ContactSubtitle extends StatelessWidget {
  final Contact contact;

  const _ContactSubtitle({required this.contact});

  @override
  Widget build(BuildContext context) {
    final primaryPhone = contact.primaryPhone;
    final details = <String>[
      if (contact.organization.isNotEmpty) contact.organization,
      if (contact.category.isNotEmpty) contact.category,
      ?primaryPhone,
      if (contact.phones.length > 1) tr(context, moreNumbers(contact.phones.length - 1), '${contact.phones.length - 1} more numbers'),
    ];
    if (details.isEmpty) {
      return Text(tr(context, 'لا توجد تفاصيل إضافية', 'No additional details'));
    }
    // The phone runs through LtrText so `+967…` never inverts inside the
    // Arabic RTL list, while the surrounding copy keeps the ambient RTL.
    final children = <Widget>[
      for (var index = 0; index < details.length; index++) ...<Widget>[
        if (index > 0) const Text(' • '),
        if (primaryPhone != null && details[index] == primaryPhone)
          LtrText(primaryPhone, maxLines: 1, overflow: TextOverflow.ellipsis)
        else
          Text(details[index], maxLines: 1, overflow: TextOverflow.ellipsis),
      ],
    ];
    return Wrap(
      spacing: 2,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

class _EmptyContacts extends StatelessWidget {
  final String message;

  const _EmptyContacts({required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.people_outline, size: 72, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text(message, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;

  const _ErrorState({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline, size: 52),
            const SizedBox(height: 12),
            Text(
              tr(context, 'تعذر تحميل جهات الاتصال', 'Could not load contacts'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text('تعذّر إكمال العملية. حاول مرة أخرى.', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: Text(tr(context, 'إعادة المحاولة', 'Try again')),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactAvatar extends StatelessWidget {
  final Contact contact;

  const _ContactAvatar({required this.contact});

  @override
  Widget build(BuildContext context) {
    final name = contact.displayName.trim();
    return CircleAvatar(
      child: name.isEmpty
          ? const Icon(Icons.person_outline)
          : Text(String.fromCharCode(name.runes.first)),
    );
  }
}

class _TrustChip extends StatelessWidget {
  final TrustLevel level;

  const _TrustChip({required this.level});

  @override
  Widget build(BuildContext context) {
    final label = trustLevelLabel(context, level);
    return Chip(
      avatar: Icon(switch (level) {
        TrustLevel.trusted || TrustLevel.veryTrusted => Icons.verified_outlined,
        TrustLevel.needsFollowUp => Icons.schedule,
        _ => Icons.warning_amber,
      }, size: 16),
      label: Text(label, style: Theme.of(context).textTheme.labelSmall),
      visualDensity: VisualDensity.compact,
    );
  }
}
