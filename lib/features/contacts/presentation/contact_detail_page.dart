import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/phone/phone_number_normalizer.dart';
import '../../../core/ui/app_copy.dart';
import '../domain/contact.dart';

class ContactDetailPage extends ConsumerWidget {
  final Contact contact;

  const ContactDetailPage({required this.contact, super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(contact.displayName),
          bottom: TabBar(
            tabs: <Widget>[
              Tab(text: tr(context, 'البيانات', 'Details')),
              Tab(text: tr(context, 'السجل الزمني', 'History')),
            ],
          ),
        ),
        body: TabBarView(
          children: <Widget>[
            _DetailsTab(contact: contact, onCommunication: (channel) => _communicate(context, ref, channel)),
            _HistoryTab(contact: contact),
          ],
        ),
      ),
    );
  }

  Future<void> _communicate(
    BuildContext context,
    WidgetRef ref,
    String channel,
  ) async {
    final phone = _firstActivePhone(contact.phones);
    if (phone == null) {
      return;
    }
    final digits = phoneDigitsForWhatsApp(phone.normalizedNumber);
    final channelLabel = _channelLabel(context, channel);
    final communicationTitle = '${tr(context, 'تواصل عبر', 'Contact via')} $channelLabel';
    final uri = switch (channel) {
      'call' => Uri(scheme: 'tel', path: phone.normalizedNumber),
      'whatsapp' => Uri.parse('https://wa.me/$digits'),
      _ => Uri(scheme: 'sms', path: phone.normalizedNumber),
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr(context, 'فتح قناة التواصل؟', 'Open communication channel?')),
        content: Text(
          tr(
            context,
            'سيتم فتح تطبيق $channelLabel فقط، ولن يتم إرسال أي شيء تلقائياً.',
            'Only $channelLabel will open. Nothing will be sent automatically.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr(context, 'إلغاء', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(tr(context, 'فتح', 'Open')),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (opened && context.mounted) {
      final repository = await ref.read(contactsRepositoryProvider.future);
      await repository.recordCommunication(
        entityId: contact.id,
        channel: channel,
        title: communicationTitle,
      );
      ref.invalidate(timelineEventsProvider);
    }
  }

  String _channelLabel(BuildContext context, String channel) {
    return switch (channel) {
      'call' => tr(context, 'الاتصال', 'phone call'),
      'whatsapp' => 'WhatsApp',
      _ => tr(context, 'الرسائل النصية', 'SMS'),
    };
  }
}

class _DetailsTab extends StatelessWidget {
  final Contact contact;
  final ValueChanged<String> onCommunication;

  const _DetailsTab({required this.contact, required this.onCommunication});

  @override
  Widget build(BuildContext context) {
    final primaryPhone = _firstActivePhone(contact.phones);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
      children: <Widget>[
        CircleAvatar(
          radius: 44,
          child: contact.displayName.trim().isEmpty
              ? const Icon(Icons.person_outline, size: 40)
              : Text(
                  String.fromCharCode(contact.displayName.runes.first),
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
        ),
        const SizedBox(height: 12),
        Text(
          contact.displayName,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
        if (contact.organization.isNotEmpty || contact.jobTitle.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              [contact.jobTitle, contact.organization].where((item) => item.isNotEmpty).join(' • '),
              textAlign: TextAlign.center,
            ),
          ),
        const SizedBox(height: 12),
        Center(child: _TrustBadge(level: contact.trustLevel)),
        if (contact.tagNames.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: contact.tagNames.map((tag) => Chip(label: Text(tag))).toList(growable: false),
          ),
        ],
        const SizedBox(height: 18),
        if (primaryPhone != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    onPressed: () => onCommunication('call'),
                    icon: const Icon(Icons.call_outlined),
                    label: Text(tr(context, 'اتصال', 'Call')),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => onCommunication('whatsapp'),
                    icon: const Icon(Icons.chat_outlined),
                    label: const Text('WhatsApp'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => onCommunication('sms'),
                    icon: const Icon(Icons.sms_outlined),
                    label: Text(tr(context, 'رسالة', 'SMS')),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 12),
        Card(
          child: Column(
            children: <Widget>[
              for (var index = 0; index < contact.phones.length; index++) ...<Widget>[
                ListTile(
                  leading: const Icon(Icons.phone_outlined),
                  title: Text(contact.phones[index].number),
                  subtitle: Text(_phoneLabel(context, contact.phones[index].label)),
                  trailing: contact.phones[index].isPrimary
                      ? const Icon(Icons.star, size: 18)
                      : null,
                ),
                if (index < contact.phones.length - 1) const Divider(height: 1),
              ],
            ],
          ),
        ),
        if (contact.city.isNotEmpty || contact.notes.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                [contact.city, contact.notes].where((item) => item.isNotEmpty).join('\n'),
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _phoneLabel(BuildContext context, String value) {
    return switch (value) {
      'work' => tr(context, 'عمل', 'Work'),
      'home' => tr(context, 'منزل', 'Home'),
      'whatsapp' => 'WhatsApp',
      'other' => tr(context, 'أخرى', 'Other'),
      _ => tr(context, 'جوال', 'Mobile'),
    };
  }
}

class _HistoryTab extends ConsumerWidget {
  final Contact contact;

  const _HistoryTab({required this.contact});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final events = ref.watch(timelineForEntityProvider(contact.id));
    final ownership = ref.watch(ownershipHistoryProvider(contact.id));
    if (events.hasError || ownership.hasError) {
      return Center(child: Text('${events.error ?? ownership.error}'));
    }
    if (!events.hasValue || !ownership.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    final rows = <dynamic>[...events.value!, ...ownership.value!];
    rows.sort((a, b) {
      final left = a is TimelineEventRecord ? a.occurredAtUtc : (a as PhoneOwnershipHistoryRecord).changedAtUtc;
      final right = b is TimelineEventRecord ? b.occurredAtUtc : (b as PhoneOwnershipHistoryRecord).changedAtUtc;
      return right.compareTo(left);
    });
    if (rows.isEmpty) {
      return Center(child: Text(tr(context, 'لا يوجد سجل بعد', 'No history yet')));
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
      itemCount: rows.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = rows[index];
        if (item is TimelineEventRecord) {
          return _HistoryTile(
            icon: Icons.timeline_outlined,
            title: item.title,
            subtitle: '${item.description}\n${item.occurredAtUtc}',
          );
        }
        final history = item as PhoneOwnershipHistoryRecord;
        return _HistoryTile(
          icon: history.changeType == PhoneChangeType.rename ? Icons.edit_outlined : Icons.swap_horiz,
          title: history.changeType == PhoneChangeType.rename
              ? tr(context, 'تعديل اسم', 'Name change')
              : tr(context, 'نقل ملكية رقم', 'Phone ownership transfer'),
          subtitle: '${history.previousDisplayName} → ${history.newDisplayName}\n${history.reason}',
        );
      },
    );
  }
}

class _HistoryTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _HistoryTile({required this.icon, required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
        title: Text(title),
        subtitle: Text(subtitle),
        isThreeLine: true,
      ),
    );
  }
}

ContactPhone? _firstActivePhone(List<ContactPhone> phones) {
  for (final phone in phones) {
    if (phone.isActive) {
      return phone;
    }
  }
  return null;
}

class _TrustBadge extends StatelessWidget {
  final TrustLevel level;

  const _TrustBadge({required this.level});

  @override
  Widget build(BuildContext context) {
    final label = switch (level) {
      TrustLevel.trusted => 'موثوق',
      TrustLevel.normal => 'عادي',
      TrustLevel.needsReview => 'يحتاج مراجعة',
      TrustLevel.suspicious => 'مريب',
      TrustLevel.blocked => 'محظور',
      TrustLevel.fraud => 'احتيال',
    };
    final color = switch (level) {
      TrustLevel.trusted => Colors.green,
      TrustLevel.suspicious || TrustLevel.fraud => Colors.red,
      TrustLevel.blocked => Colors.grey,
      _ => Theme.of(context).colorScheme.primary,
    };
    return Chip(
      avatar: Icon(Icons.verified_user_outlined, size: 16, color: color),
      label: Text(label),
    );
  }
}
