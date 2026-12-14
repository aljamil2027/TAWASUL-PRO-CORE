import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/ui/app_copy.dart';
import '../../../core/ui/contact_initial.dart';
import '../../../core/ui/ltr_text.dart';
import '../data/communication_launcher.dart';
import '../domain/communication_channels.dart';
import '../domain/contact.dart';
import 'contact_card.dart' show channelActiveIconColor, channelCircleColor, channelDisabledIconColor, channelDisabledSurfaceColor;

class ContactDetailPage extends ConsumerWidget {
  final Contact contact;

  const ContactDetailPage({required this.contact, super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Prefer the freshly loaded record so trust/phone changes made on this
    // screen never render stale; fall back to the route argument while the
    // refresh is loading or unavailable.
    final refresh = ref.watch(contactDetailProvider(contact.id));
    final activeContact = refresh.maybeWhen(
      data: (value) => value ?? contact,
      orElse: () => contact,
    );
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(activeContact.displayName),
          bottom: TabBar(
            tabs: <Widget>[
              Tab(text: tr(context, 'البيانات', 'Details')),
              Tab(text: tr(context, 'السجل الزمني', 'History')),
            ],
          ),
        ),
        body: TabBarView(
          children: <Widget>[
            _DetailsTab(
              contact: activeContact,
              onCommunication: (channel) =>
                  _communicate(context, ref, activeContact, channel),
            ),
            _HistoryTab(contact: activeContact),
          ],
        ),
      ),
    );
  }

  Future<void> _communicate(
    BuildContext context,
    WidgetRef ref,
    Contact contact,
    CommunicationChannel channel,
  ) async {
    final country = await ref.read(defaultCountryCodeProvider.future);
    final repository = await ref.read(contactsRepositoryProvider.future);
    final launcher = CommunicationLauncher(
      bridge: ref.read(communicationBridgeProvider), repository: repository,
    );
    final result = await launcher.launch(channel, contact, defaultCountryCode: country);
    if (!context.mounted) return;
    switch (result) {
      case ChannelLaunchResult.opened:
        ref.invalidate(timelineEventsProvider);
        ref.invalidate(timelineForEntityProvider(contact.id));
      case ChannelLaunchResult.invalid:
        _showMessage(context, channel == CommunicationChannel.signal
            ? CommunicationUris.missingSignalReason : CommunicationUris.missingPhoneReason);
      case ChannelLaunchResult.unavailable:
        _showMessage(context, 'التطبيق غير مثبت أو غير متاح.');
      case ChannelLaunchResult.failed:
        _showMessage(context, 'تعذر فتح التطبيق.');
    }
  }
}

class _DetailsTab extends ConsumerWidget {
  final Contact contact;
  final ValueChanged<CommunicationChannel> onCommunication;

  const _DetailsTab({required this.contact, required this.onCommunication});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final country = ref.watch(defaultCountryCodeProvider).asData?.value;
    final infoEntries = <Widget>[
      if (contact.fullName.isNotEmpty)
        _infoLine(context, tr(context, 'الاسم الكامل', 'Full name'), contact.fullName),
      if (contact.middleName.isNotEmpty)
        _infoLine(context, tr(context, 'الاسم الأوسط', 'Middle name'), contact.middleName),
      if (contact.shortName.isNotEmpty)
        _infoLine(context, tr(context, 'الاسم المختصر', 'Short name'), contact.shortName),
      if (contact.englishName.isNotEmpty)
        _infoLine(context, tr(context, 'الاسم الإنجليزي', 'English name'), contact.englishName, ltr: true),
      if (contact.gender != null && contact.gender!.isNotEmpty)
        _infoLine(context, tr(context, 'الجنس', 'Gender'), _genderLabel(context, contact.gender!)),
      if (contact.birthDate != null && contact.birthDate!.isNotEmpty)
        _infoLine(context, tr(context, 'تاريخ الميلاد', 'Birth date'), contact.birthDate!, ltr: true),
      if (contact.region.isNotEmpty)
        _infoLine(context, tr(context, 'المنطقة', 'Region'), contact.region),
      if (contact.country.isNotEmpty)
        _infoLine(context, tr(context, 'الدولة', 'Country'), contact.country),
      if (contact.address.isNotEmpty)
        _infoLine(context, tr(context, 'العنوان', 'Address'), contact.address),
      if (contact.email.isNotEmpty)
        _infoLine(context, tr(context, 'البريد الإلكتروني', 'Email'), contact.email, ltr: true),
      if (contact.website.isNotEmpty)
        _infoLine(context, tr(context, 'الموقع الإلكتروني', 'Website'), contact.website, ltr: true),
      if (contact.firstMetAt != null && contact.firstMetAt!.isNotEmpty)
        _infoLine(context, tr(context, 'أول لقاء', 'First met'), contact.firstMetAt!, ltr: true),
      if (contact.source.isNotEmpty)
        _infoLine(context, tr(context, 'المصدر', 'Source'), contact.source),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
      children: <Widget>[
        _avatar(context),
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
        const SizedBox(height: 8),
        Center(
          child: OutlinedButton.icon(
            onPressed: () => _changeTrustLevel(context, ref),
            icon: const Icon(Icons.verified_user_outlined, size: 18),
            label: Text(tr(context, 'تغيير مستوى الثقة', 'Change trust level')),
          ),
        ),
        _trustHistorySection(context, ref),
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
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: <Widget>[
                for (final channel in CommunicationChannel.values)
                  _ChannelButton(
                    channel: channel,
                    valid: (country != null || channel == CommunicationChannel.signal) &&
                        CommunicationUris.build(channel, contact, defaultCountryCode: country ?? '+967') != null,
                    onTap: () => onCommunication(channel),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, top: 4),
          child: Text(CommunicationUris.signalPrivacyHint,
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall),
        ),
        const SizedBox(height: 12),
        _SectionHeading(title: tr(context, 'أرقام الهاتف', 'Phone numbers')),
        const SizedBox(height: 6),
        Card(
          child: Column(
            children: <Widget>[
              for (var index = 0; index < contact.phones.length; index++) ...<Widget>[
                _phoneTile(context, ref, contact.phones[index]),
                if (index < contact.phones.length - 1) const Divider(height: 1),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _aliasesSection(context, ref),
        if (infoEntries.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: infoEntries),
            ),
          ),
        ],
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

  Widget _avatar(BuildContext context) {
    final avatarPath = contact.avatarPath.trim();
    if (avatarPath.isNotEmpty && File(avatarPath).existsSync()) {
      return CircleAvatar(
        radius: 44,
        backgroundImage: FileImage(File(avatarPath)),
      );
    }
    return CircleAvatar(
      radius: 44,
      child: ContactInitial(contact.displayName,
        iconSize: 40, style: Theme.of(context).textTheme.headlineMedium),
    );
  }

  Widget _infoLine(
    BuildContext context,
    String label,
    String value, {
    bool ltr = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          if (ltr) LtrText(value) else Text(value),
        ],
      ),
    );
  }

  String _genderLabel(BuildContext context, String value) {
    return switch (value) {
      'male' => tr(context, 'ذكر', 'Male'),
      'female' => tr(context, 'أنثى', 'Female'),
      'other' => tr(context, 'آخر', 'Other'),
      _ => value,
    };
  }

  Widget _trustHistorySection(BuildContext context, WidgetRef ref) {
    final history = ref.watch(trustHistoryProvider(contact.id));
    return history.maybeWhen(
      data: (rows) {
        if (rows.isEmpty) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Card(
            child: ExpansionTile(
              title: Text(tr(context, 'سجل الثقة', 'Trust history')),
              children: <Widget>[
                for (final row in rows)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.history, size: 18),
                    title: Text(
                      row.oldLevel == null
                          ? trustLevelLabel(context, row.newLevel)
                          : '${trustLevelLabel(context, row.oldLevel!)} → ${trustLevelLabel(context, row.newLevel)}',
                    ),
                    subtitle: Text(
                      <String>[
                        localArabicTime(row.changedAt),
                        if (row.reason.isNotEmpty) row.reason,
                        if (row.note.isNotEmpty) row.note,
                        arabicKey(row.changedBy),
                      ].join('\n'),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }

  Widget _phoneTile(BuildContext context, WidgetRef ref, ContactPhone phone) {
    return ListTile(
      leading: const Icon(Icons.phone_outlined),
      title: LtrText(phone.number),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(phoneTypeLabel(context, phone.phoneType)),
          if (phone.status != PhoneStatus.active)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Chip(
                label: Text(phoneStatusLabel(context, phone.status)),
                visualDensity: VisualDensity.compact,
              ),
            ),
          if (phone.carrier.isNotEmpty) Text(phone.carrier),
          if (phone.notes.isNotEmpty) Text(phone.notes),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (phone.isPrimary)
            const Padding(
              padding: EdgeInsetsDirectional.only(end: 4),
              child: Icon(Icons.star, size: 18, color: Colors.amber),
            ),
          if (phone.id != null)
            PopupMenuButton<String>(
              tooltip: tr(context, 'خيارات الرقم', 'Number options'),
              onSelected: (value) => _setPhoneStatus(context, ref, phone, value),
              itemBuilder: (menuContext) => _phoneMenuItems(menuContext, phone),
            ),
        ],
      ),
    );
  }

  List<PopupMenuEntry<String>> _phoneMenuItems(BuildContext context, ContactPhone phone) {
    if (phone.status == PhoneStatus.active) {
      return <PopupMenuEntry<String>>[
        PopupMenuItem(
          value: 'deactivate',
          child: Text(tr(context, 'تعطيل الرقم', 'Disable number')),
        ),
        PopupMenuItem(
          value: 'archive',
          child: Text(tr(context, 'أرشفة الرقم', 'Archive number')),
        ),
      ];
    }
    return <PopupMenuEntry<String>>[
      PopupMenuItem(
        value: 'activate',
        child: Text(
          phone.status == PhoneStatus.archived
              ? tr(context, 'استعادة الرقم', 'Restore number')
              : tr(context, 'تفعيل الرقم', 'Enable number'),
        ),
      ),
    ];
  }

  Future<void> _setPhoneStatus(
    BuildContext context,
    WidgetRef ref,
    ContactPhone phone,
    String action,
  ) async {
    if (phone.id == null) {
      return;
    }
    final status = switch (action) {
      'activate' => PhoneStatus.active,
      'archive' => PhoneStatus.archived,
      _ => PhoneStatus.inactive,
    };
    try {
      final repository = await ref.read(contactsRepositoryProvider.future);
      await repository.setPhoneStatus(phoneId: phone.id!, status: status);
      ref.invalidate(contactDetailProvider(contact.id));
      ref.invalidate(contactsProvider(''));
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineForEntityProvider(contact.id));
      if (context.mounted) {
        _showMessage(context, tr(context, 'تم تحديث حالة الرقم', 'Number status updated'));
      }
    } catch (_) {
      if (context.mounted) {
        _showMessage(context, 'تعذّر إكمال العملية. حاول مرة أخرى.');
      }
    }
  }

  Widget _aliasesSection(BuildContext context, WidgetRef ref) {
    return Card(
      child: ExpansionTile(
        title: Text(tr(context, 'الأسماء السابقة والبديلة', 'Previous and alternative names')),
        subtitle: contact.aliases.isEmpty
            ? Text(tr(context, 'لا توجد أسماء بديلة بعد', 'No aliases yet'))
            : null,
        children: <Widget>[
          for (final alias in contact.aliases)
            ListTile(
              dense: true,
              leading: Icon(
                alias.aliasType == ContactAliasType.previous
                    ? Icons.history
                    : Icons.alternate_email,
                size: 20,
              ),
              title: Text(alias.aliasValue),
              subtitle: alias.note.isEmpty ? null : Text(alias.note),
              trailing: IconButton(
                tooltip: tr(context, 'حذف الاسم البديل', 'Remove alias'),
                onPressed: () => _removeAlias(context, ref, alias),
                icon: const Icon(Icons.delete_outline),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextButton.icon(
              onPressed: () => _addAlias(context, ref),
              icon: const Icon(Icons.add),
              label: Text(tr(context, 'إضافة اسم بديل', 'Add alias')),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _addAlias(BuildContext context, WidgetRef ref) async {
    var aliasType = ContactAliasType.previous;
    final valueController = TextEditingController();
    final noteController = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (builderContext, setDialogState) => AlertDialog(
          title: Text(tr(builderContext, 'إضافة اسم بديل', 'Add alias')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                DropdownButtonFormField<ContactAliasType>(
                  initialValue: aliasType,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'نوع الاسم', 'Alias type'),
                  ),
                  items: <DropdownMenuItem<ContactAliasType>>[
                    DropdownMenuItem<ContactAliasType>(
                      value: ContactAliasType.previous,
                      child: Text(tr(builderContext, 'اسم سابق', 'Previous name')),
                    ),
                    DropdownMenuItem<ContactAliasType>(
                      value: ContactAliasType.alternative,
                      child: Text(tr(builderContext, 'اسم بديل', 'Alternative name')),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => aliasType = value);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: valueController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'الاسم', 'Name value'),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: noteController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'ملاحظة (اختياري)', 'Note (optional)'),
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr(builderContext, 'إلغاء', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr(builderContext, 'حفظ', 'Save')),
            ),
          ],
        ),
      ),
    );
    final value = valueController.text.trim();
    final note = noteController.text.trim();
    valueController.dispose();
    noteController.dispose();
    if (saved != true || !context.mounted) {
      return;
    }
    if (value.isEmpty) {
      _showMessage(context, tr(context, 'اكتب الاسم البديل أولاً', 'Enter the alias value first'));
      return;
    }
    try {
      final repository = await ref.read(contactsRepositoryProvider.future);
      await repository.addAlias(
        contact.id,
        aliasType: aliasType,
        aliasValue: value,
        note: note,
      );
      ref.invalidate(contactDetailProvider(contact.id));
      ref.invalidate(contactsProvider(''));
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
    } catch (_) {
      if (context.mounted) {
        _showMessage(context, 'تعذّر إكمال العملية. حاول مرة أخرى.');
      }
    }
  }

  Future<void> _removeAlias(
    BuildContext context,
    WidgetRef ref,
    ContactAliasRecord alias,
  ) async {
    try {
      final repository = await ref.read(contactsRepositoryProvider.future);
      await repository.removeAlias(alias.id);
      ref.invalidate(contactDetailProvider(contact.id));
      ref.invalidate(contactsProvider(''));
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
    } catch (_) {
      if (context.mounted) {
        _showMessage(context, 'تعذّر إكمال العملية. حاول مرة أخرى.');
      }
    }
  }

  /// Trust transition dialog: the level list covers all eight states and the
  /// reason field is labelled mandatory for risk-inducing levels (the
  /// repository enforces it).
  Future<void> _changeTrustLevel(BuildContext context, WidgetRef ref) async {
    var selected = contact.trustLevel;
    final reasonController = TextEditingController();
    final noteController = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (builderContext, setDialogState) => AlertDialog(
          title: Text(tr(builderContext, 'تغيير مستوى الثقة', 'Change trust level')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                DropdownButtonFormField<TrustLevel>(
                  initialValue: selected,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'مستوى الثقة', 'Trust level'),
                  ),
                  items: TrustLevel.values
                      .map(
                        (level) => DropdownMenuItem<TrustLevel>(
                          value: level,
                          child: Text(trustLevelLabel(builderContext, level)),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selected = value);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  decoration: InputDecoration(
                    labelText: trustLevelRequiresReason(selected)
                        ? tr(builderContext, 'السبب (إلزامي)', 'Reason (required)')
                        : tr(builderContext, 'السبب (اختياري)', 'Reason (optional)'),
                    helperText: tr(
                      builderContext,
                      'السبب إلزامي عند التصنيف كمشكوك فيه أو مزعج أو محظور أو احتيالي.',
                      'A reason is required for suspicious, spam, blocked, or fraud.',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: noteController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'ملاحظة (اختياري)', 'Note (optional)'),
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr(builderContext, 'إلغاء', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr(builderContext, 'حفظ', 'Save')),
            ),
          ],
        ),
      ),
    );
    final reason = reasonController.text.trim();
    final note = noteController.text.trim();
    reasonController.dispose();
    noteController.dispose();
    if (saved != true || !context.mounted) {
      return;
    }
    try {
      final repository = await ref.read(contactsRepositoryProvider.future);
      await repository.setTrustLevel(
        contact.id,
        level: selected,
        reason: reason,
        note: note,
        changedBy: 'user',
      );
      ref.invalidate(trustHistoryProvider(contact.id));
      ref.invalidate(contactDetailProvider(contact.id));
      ref.invalidate(contactsProvider(''));
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineForEntityProvider(contact.id));
      if (context.mounted) {
        _showMessage(context, tr(context, 'تم تحديث مستوى الثقة', 'Trust level updated'));
      }
    } catch (_) {
      if (context.mounted) {
        _showMessage(context, 'تعذّر إكمال العملية. حاول مرة أخرى.');
      }
    }
  }
}

class _HistoryTab extends ConsumerWidget {
  final Contact contact;

  const _HistoryTab({required this.contact});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final events = ref.watch(timelineForEntityProvider(contact.id));
    final ownership = ref.watch(ownershipHistoryProvider(contact.id));
    final identity = ref.watch(phoneIdentityHistoryProvider(contact.id));
    final trust = ref.watch(trustHistoryProvider(contact.id));
    final classification = ref.watch(classificationHistoryForProvider(contact.id));
    if (events.hasError ||
        ownership.hasError ||
        identity.hasError ||
        trust.hasError ||
        classification.hasError) {
      return Center(
        child: Text('تعذّر تحميل السجل.'),
      );
    }
    if (!events.hasValue ||
        !ownership.hasValue ||
        !identity.hasValue ||
        !trust.hasValue ||
        !classification.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    final entries = <_HistoryEntry>[
      for (final event in events.value!)
        _HistoryEntry(
          _epochMs(event.occurredAtUtc),
          _HistoryTile(
            icon: Icons.timeline_outlined,
            title: event.title,
            subtitle: Text('${eventCopy(event)}\n${localArabicTime(event.occurredAtUtc)}'),
          ),
        ),
      for (final row in ownership.value!)
        _HistoryEntry(
          _epochMs(row.changedAtUtc),
          _HistoryTile(
            icon: row.changeType == PhoneChangeType.rename
                ? Icons.edit_outlined
                : Icons.swap_horiz,
            title: row.changeType == PhoneChangeType.rename
                ? tr(context, 'تعديل اسم', 'Name change')
                : tr(context, 'نقل ملكية رقم', 'Phone ownership transfer'),
            subtitle: Text('${row.previousDisplayName} → ${row.newDisplayName}\n${row.reason}'),
          ),
        ),
      for (final row in identity.value!)
        _HistoryEntry(
          _epochMs(row.changedAt),
          _HistoryTile(
            icon: Icons.smartphone_outlined,
            title: tr(context, 'تغير مالك الرقم', 'Phone ownership change'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('${row.previousOwnerName} → ${row.currentOwnerName}'),
                LtrText(row.normalizedNumber),
                if (row.reason.isNotEmpty) Text(row.reason),
                if (row.notes.isNotEmpty) Text(row.notes),
              ],
            ),
          ),
        ),
      for (final row in classification.value!)
        _HistoryEntry(
          _epochMs(row['changed_at_utc'] as String? ?? ''),
          _HistoryTile(
            icon: Icons.category_outlined,
            title: '${arabicKey(row['action'])} · ${row['category_name_snapshot']}',
            subtitle: Text('${arabicKey(row['source'])} · ${localArabicTime(row['changed_at_utc'])}'),
          ),
        ),
      for (final row in trust.value!)
        _HistoryEntry(
          _epochMs(row.changedAt),
          _HistoryTile(
            icon: Icons.verified_user_outlined,
            title: tr(context, 'تغيير مستوى الثقة', 'Trust level change'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  row.oldLevel == null
                      ? trustLevelLabel(context, row.newLevel)
                      : '${trustLevelLabel(context, row.oldLevel!)} → ${trustLevelLabel(context, row.newLevel)}',
                ),
                Text(localArabicTime(row.changedAt)),
                if (row.reason.isNotEmpty) Text(row.reason),
              ],
            ),
          ),
        ),
    ];
    entries.sort((a, b) => b.epochMs.compareTo(a.epochMs));
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _recordOwnershipChange(context, ref),
              icon: const Icon(Icons.swap_horiz),
              label: Text(tr(context, 'تسجيل تغيير ملكية رقم', 'Record phone ownership change')),
            ),
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? Center(child: Text(tr(context, 'لا يوجد سجل بعد', 'No history yet')))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) => entries[index].tile,
                ),
        ),
      ],
    );
  }

  /// Dialog that appends one row to `phone_identity_history` for the contact's
  /// number, with an optional historical change date.
  Future<void> _recordOwnershipChange(BuildContext context, WidgetRef ref) async {
    final candidates = contact.phones
        .where((phone) => phone.normalizedNumber.isNotEmpty || phone.number.isNotEmpty)
        .toList(growable: false);
    if (candidates.isEmpty) {
      _showMessage(context, tr(context, 'لا يوجد أرقام مسجلة', 'No stored numbers'));
      return;
    }
    var selectedNumber = candidates.first.normalizedNumber.isNotEmpty
        ? candidates.first.normalizedNumber
        : candidates.first.number;
    final previousController = TextEditingController();
    final reasonController = TextEditingController();
    final notesController = TextEditingController();
    final dateController = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (builderContext, setDialogState) => AlertDialog(
          title: Text(
            tr(builderContext, 'تسجيل تغيير ملكية رقم', 'Record phone ownership change'),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                DropdownButtonFormField<String>(
                  initialValue: selectedNumber,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'الرقم', 'Number'),
                  ),
                  items: candidates
                      .map(
                        (phone) => DropdownMenuItem<String>(
                          value: phone.normalizedNumber.isNotEmpty
                              ? phone.normalizedNumber
                              : phone.number,
                          child: LtrText(
                            phone.normalizedNumber.isNotEmpty
                                ? phone.normalizedNumber
                                : phone.number,
                          ),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selectedNumber = value);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: previousController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'المالك السابق', 'Previous owner'),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${tr(builderContext, 'المالك الحالي', 'Current owner')}: ${contact.displayName}',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: dateController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'تاريخ التغيير (اختياري)', 'Change date (optional)'),
                    hintText: 'YYYY-MM-DD',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'السبب (اختياري)', 'Reason (optional)'),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: notesController,
                  decoration: InputDecoration(
                    labelText: tr(builderContext, 'ملاحظات (اختياري)', 'Notes (optional)'),
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr(builderContext, 'إلغاء', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr(builderContext, 'تسجيل', 'Record')),
            ),
          ],
        ),
      ),
    );
    final previousOwner = previousController.text.trim();
    final reason = reasonController.text.trim();
    final notes = notesController.text.trim();
    final dateText = dateController.text.trim();
    previousController.dispose();
    reasonController.dispose();
    notesController.dispose();
    dateController.dispose();
    if (saved != true || !context.mounted) {
      return;
    }
    if (previousOwner.isEmpty) {
      _showMessage(context, tr(context, 'اكتب اسم المالك السابق', 'Enter the previous owner name'));
      return;
    }
    String? changedAt;
    if (dateText.isNotEmpty) {
      final parsed = DateTime.tryParse(dateText);
      if (parsed == null) {
        _showMessage(
          context,
          tr(context, 'صيغة التاريخ غير صحيحة (YYYY-MM-DD)', 'Invalid date format (YYYY-MM-DD)'),
        );
        return;
      }
      changedAt = parsed.toUtc().toIso8601String();
    }
    try {
      final repository = await ref.read(contactsRepositoryProvider.future);
      await repository.recordPhoneIdentityChange(
        normalizedNumber: selectedNumber,
        previousOwnerName: previousOwner,
        currentEntityId: contact.id,
        currentOwnerName: contact.displayName,
        changedAt: changedAt,
        reason: reason,
        source: 'app',
        notes: notes,
      );
      ref.invalidate(phoneIdentityHistoryProvider(contact.id));
      if (context.mounted) {
        _showMessage(context, tr(context, 'تم تسجيل تغيير الملكية', 'Ownership change recorded'));
      }
    } catch (_) {
      if (context.mounted) {
        _showMessage(context, 'تعذّر إكمال العملية. حاول مرة أخرى.');
      }
    }
  }
}

class _HistoryEntry {
  final int epochMs;
  final Widget tile;

  const _HistoryEntry(this.epochMs, this.tile);
}

class _HistoryTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget subtitle;

  const _HistoryTile({required this.icon, required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
        title: Text(title),
        subtitle: subtitle,
        isThreeLine: true,
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  final String title;

  const _SectionHeading({required this.title});

  @override
  Widget build(BuildContext context) {
    return Text(title, style: Theme.of(context).textTheme.titleMedium);
  }
}

class _TrustBadge extends StatelessWidget {
  final TrustLevel level;

  const _TrustBadge({required this.level});

  @override
  Widget build(BuildContext context) {
    final color = switch (level) {
      TrustLevel.veryTrusted || TrustLevel.trusted => Colors.green,
      TrustLevel.needsFollowUp => Colors.orange,
      TrustLevel.unknown => Colors.blueGrey,
      TrustLevel.suspicious || TrustLevel.spam || TrustLevel.potentialFraud => Colors.red,
      TrustLevel.blocked => Colors.grey,
    };
    return Chip(
      avatar: Icon(Icons.verified_user_outlined, size: 16, color: color),
      label: Text(trustLevelLabel(context, level)),
    );
  }
}

class _ChannelButton extends ConsumerWidget {
  final CommunicationChannel channel;
  final bool valid;
  final VoidCallback onTap;
  const _ChannelButton({required this.channel, required this.valid, required this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installed = ref.watch(channelAvailableProvider(channel)).asData?.value ?? false;
    final enabled = valid && (installed || channel == CommunicationChannel.signal);
    final icon = switch (channel) {
      CommunicationChannel.call => Icons.call_outlined,
      CommunicationChannel.whatsapp => Icons.chat_outlined,
      CommunicationChannel.sms => Icons.sms_outlined,
      CommunicationChannel.telegram => Icons.send_outlined,
      CommunicationChannel.signal => Icons.forum_outlined,
    };
    final hint = channel == CommunicationChannel.signal
        ? '${valid ? '' : '${CommunicationUris.missingSignalReason} '}${CommunicationUris.signalPrivacyHint}'
        : valid ? (installed ? '' : 'التطبيق غير مثبت أو غير متاح.') : CommunicationUris.missingPhoneReason;
    final brightness = Theme.of(context).brightness;
    final iconColor = enabled
        ? channelActiveIconColor(channel, brightness)
        : channelDisabledIconColor(brightness);
    final circleColor = enabled
        ? channelCircleColor(channel, brightness)
        : channelDisabledSurfaceColor(brightness);
    return Semantics(
      label: channel.label,
      hint: hint,
      button: true,
      enabled: enabled,
      child: ExcludeSemantics(
        child: Tooltip(
          message: hint.isEmpty ? channel.label : hint,
          child: SizedBox(
            width: 76,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                InkWell(
                  onTap: enabled ? onTap : null,
                  customBorder: const CircleBorder(),
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: circleColor,
                      border: enabled ? null : Border.all(color: iconColor),
                    ),
                    child: Icon(icon, color: iconColor, size: 22),
                  ),
                ),
                const SizedBox(height: 4),
                Text(channel.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: iconColor)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

int _epochMs(String value) => DateTime.tryParse(value)?.millisecondsSinceEpoch ?? 0;

void _showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
