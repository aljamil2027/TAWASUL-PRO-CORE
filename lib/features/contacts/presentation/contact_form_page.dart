import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/phone/phone_number_normalizer.dart' as phone_normalizer;
import '../../../core/ui/app_copy.dart';
import '../data/contacts_repository.dart';
import '../domain/contact.dart';

class ContactFormPage extends ConsumerStatefulWidget {
  final Contact? contact;

  const ContactFormPage({this.contact, super.key});

  @override
  ConsumerState<ContactFormPage> createState() => _ContactFormPageState();
}

class _ContactFormPageState extends ConsumerState<ContactFormPage> {
  late final TextEditingController _displayNameController;
  late final TextEditingController _givenNameController;
  late final TextEditingController _familyNameController;
  late final TextEditingController _nicknameController;
  late final TextEditingController _organizationController;
  late final TextEditingController _jobTitleController;
  late final TextEditingController _cityController;
  late final TextEditingController _notesController;
  late final List<_PhoneControllers> _phones;
  final Set<String> _selectedTags = <String>{};
  final Set<String> _selectedDomains = <String>{};
  TrustLevel _trustLevel = TrustLevel.normal;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final contact = widget.contact;
    _displayNameController = TextEditingController(text: contact?.displayName ?? '')..addListener(_onNameChanged);
    _givenNameController = TextEditingController(text: contact?.givenName ?? '');
    _familyNameController = TextEditingController(text: contact?.familyName ?? '');
    _nicknameController = TextEditingController(text: contact?.nickname ?? '');
    _organizationController = TextEditingController(text: contact?.organization ?? '');
    _jobTitleController = TextEditingController(text: contact?.jobTitle ?? '');
    _cityController = TextEditingController(text: contact?.city ?? '');
    _notesController = TextEditingController(text: contact?.notes ?? '');
    _phones = contact == null || contact.phones.isEmpty
        ? <_PhoneControllers>[_PhoneControllers()]
        : contact.phones.map(_PhoneControllers.fromContact).toList(growable: true);
    if (contact != null) {
      _selectedTags.addAll(contact.tagNames);
      _selectedDomains.addAll(contact.lifeDomainNames);
      _trustLevel = contact.trustLevel;
    }
  }

  @override
  void dispose() {
    _displayNameController
      ..removeListener(_onNameChanged)
      ..dispose();
    for (final phone in _phones) {
      phone.dispose();
    }
    for (final controller in <TextEditingController>[
      _givenNameController,
      _familyNameController,
      _nicknameController,
      _organizationController,
      _jobTitleController,
      _cityController,
      _notesController,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _onNameChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final tags = ref.watch(tagsProvider);
    final domains = ref.watch(lifeDomainsProvider);
    final title = widget.contact == null
        ? tr(context, 'إضافة شخص', 'Add person')
        : tr(context, 'تعديل جهة الاتصال', 'Edit contact');
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Form(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 36),
          children: <Widget>[
            _AvatarPreview(name: _displayNameController.text),
            const SizedBox(height: 16),
            TextFormField(
              controller: _displayNameController,
              autofocus: widget.contact == null,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: tr(context, 'الاسم الظاهر *', 'Display name *'),
                prefixIcon: const Icon(Icons.person_outline),
              ),
            ),
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: TextFormField(
                controller: _givenNameController,
                decoration: InputDecoration(labelText: tr(context, 'الاسم الأول', 'Given name')),
              ),
              second: TextFormField(
                controller: _familyNameController,
                decoration: InputDecoration(labelText: tr(context, 'اسم العائلة', 'Family name')),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _nicknameController,
              decoration: InputDecoration(
                labelText: tr(context, 'الكنية أو الاسم المفضل', 'Nickname'),
                prefixIcon: const Icon(Icons.badge_outlined),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _organizationController,
              decoration: InputDecoration(
                labelText: tr(context, 'الجهة أو الشركة', 'Organization'),
                prefixIcon: const Icon(Icons.business_outlined),
              ),
            ),
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: TextFormField(
                controller: _jobTitleController,
                decoration: InputDecoration(labelText: tr(context, 'المسمى الوظيفي', 'Job title')),
              ),
              second: TextFormField(
                controller: _cityController,
                decoration: InputDecoration(labelText: tr(context, 'المدينة', 'City')),
              ),
            ),
            const SizedBox(height: 20),
            _SectionTitle(title: tr(context, 'أرقام الهاتف', 'Phone numbers')),
            const SizedBox(height: 8),
            for (var index = 0; index < _phones.length; index++) ...<Widget>[
              _PhoneEditor(
                controllers: _phones[index],
                canRemove: _phones.length > 1,
                onRemove: () => setState(() {
                  final removed = _phones.removeAt(index);
                  removed.dispose();
                }),
                onPrimary: () => setState(() {
                  for (final phone in _phones) {
                    phone.isPrimary = false;
                  }
                  _phones[index].isPrimary = true;
                }),
              ),
              const SizedBox(height: 8),
            ],
            OutlinedButton.icon(
              onPressed: () => setState(() => _phones.add(_PhoneControllers())),
              icon: const Icon(Icons.add),
              label: Text(tr(context, 'رقم آخر', 'Another number')),
            ),
            const SizedBox(height: 20),
            _SectionTitle(title: tr(context, 'التصنيفات', 'Tags')),
            const SizedBox(height: 8),
            tags.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Text(error.toString()),
              data: (items) => _ChoiceChips(
                labels: items.map((item) => item.name).toList(growable: false),
                selected: _selectedTags,
                onChanged: (value) => setState(() {
                  if (_selectedTags.contains(value)) {
                    _selectedTags.remove(value);
                  } else {
                    _selectedTags.add(value);
                  }
                }),
              ),
            ),
            const SizedBox(height: 18),
            _SectionTitle(title: tr(context, 'مجال الحياة', 'Life domain')),
            const SizedBox(height: 8),
            domains.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Text(error.toString()),
              data: (items) => _ChoiceChips(
                labels: items.map((item) => item.name).toList(growable: false),
                selected: _selectedDomains,
                onChanged: (value) => setState(() {
                  if (_selectedDomains.contains(value)) {
                    _selectedDomains.remove(value);
                  } else {
                    _selectedDomains.add(value);
                  }
                }),
              ),
            ),
            const SizedBox(height: 18),
            DropdownButtonFormField<TrustLevel>(
              initialValue: _trustLevel,
              decoration: InputDecoration(
                labelText: tr(context, 'مستوى الثقة', 'Trust level'),
                prefixIcon: const Icon(Icons.verified_user_outlined),
              ),
              items: TrustLevel.values
                  .map(
                    (level) => DropdownMenuItem<TrustLevel>(
                      value: level,
                      child: Text(_trustLabel(context, level)),
                    ),
                  )
                  .toList(growable: false),
              onChanged: (value) {
                if (value != null) {
                  setState(() => _trustLevel = value);
                }
              },
            ),
            const SizedBox(height: 18),
            TextFormField(
              controller: _notesController,
              minLines: 3,
              maxLines: 6,
              decoration: InputDecoration(
                labelText: tr(context, 'ملاحظات', 'Notes'),
                alignLabelWithHint: true,
                prefixIcon: const Icon(Icons.notes_outlined),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(tr(context, 'حفظ جهة الاتصال', 'Save contact')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_displayNameController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr(context, 'اكتب اسماً أولاً', 'Enter a name first'))),
      );
      return;
    }
    setState(() => _saving = true);
    final draft = ContactDraft(
      displayName: _displayNameController.text,
      givenName: _givenNameController.text,
      familyName: _familyNameController.text,
      nickname: _nicknameController.text,
      organization: _organizationController.text,
      jobTitle: _jobTitleController.text,
      city: _cityController.text,
      notes: _notesController.text,
      trustLevel: _trustLevel,
      tagNames: _selectedTags.toList(growable: false),
      lifeDomainNames: _selectedDomains.toList(growable: false),
      phones: _phones
          .map((phone) => ContactPhoneDraft(
                label: phone.label,
                number: phone.text.text,
                isPrimary: phone.isPrimary,
              ))
          .toList(growable: false),
    );
    try {
      final repository = await ref.read(contactsRepositoryProvider.future);
      final id = widget.contact == null
          ? await repository.create(draft)
          : widget.contact!.id;
      if (widget.contact == null) {
        // The ID is created before a possible ownership transfer confirmation.
        await _resolvePhoneTransfers(repository, id, draft);
      } else {
        await repository.update(id, draft);
        await _resolvePhoneTransfers(repository, id, draft);
      }
      ref.invalidate(contactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _resolvePhoneTransfers(
    ContactsRepository repository,
    String destinationId,
    ContactDraft draft,
  ) async {
    for (final phone in draft.phones) {
      final normalized = phone_normalizer.normalizePhoneNumber(
        phone.number,
        defaultCountryCode: repository.defaultCountryCode,
      );
      if (normalized.isEmpty) {
        continue;
      }
      final owner = await repository.findPhoneOwner(phone.number);
      if (owner == null) {
        continue;
      }
      final existingContact = widget.contact;
      // A phone already on this same entity is not a transfer.
      if (owner.entityId == destinationId ||
          existingContact?.phones.any((item) => item.id == owner.id) == true) {
        continue;
      }
      final decision = await _askOwnershipDecision(owner, normalized);
      if (decision == _OwnershipDecision.transfer) {
        await repository.transferPhone(
          phoneId: owner.id,
          toEntityId: destinationId,
          reason: 'أكد المستخدم انتقال الرقم إلى سجل جديد.',
        );
      } else if (decision == _OwnershipDecision.cancel) {
        throw StateError('تم إلغاء حفظ الرقم المتعارض.');
      }
    }
  }

  Future<_OwnershipDecision> _askOwnershipDecision(
    EntityPhoneRecord owner,
    String normalized,
  ) async {
    final decision = await showDialog<_OwnershipDecision>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr(context, 'الرقم مرتبط بهوية أخرى', 'This number belongs to another identity')),
        content: Text(
          tr(
            context,
            'هل هذا تعديل اسم لنفس الشخص أم انتقال الرقم لشخص جديد؟\n$normalized',
            'Is this a rename of the same person or a transfer to a new person?\n$normalized',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, _OwnershipDecision.keep),
            child: Text(tr(context, 'إبقاء الملكية', 'Keep ownership')),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext, _OwnershipDecision.cancel),
            child: Text(tr(context, 'إلغاء', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, _OwnershipDecision.transfer),
            child: Text(tr(context, 'نقل الرقم', 'Transfer number')),
          ),
        ],
      ),
    );
    return decision ?? _OwnershipDecision.keep;
  }

  String _trustLabel(BuildContext context, TrustLevel level) {
    return switch (level) {
      TrustLevel.trusted => tr(context, 'موثوق', 'Trusted'),
      TrustLevel.normal => tr(context, 'عادي', 'Normal'),
      TrustLevel.needsReview => tr(context, 'يحتاج مراجعة', 'Needs review'),
      TrustLevel.suspicious => tr(context, 'مريب', 'Suspicious'),
      TrustLevel.blocked => tr(context, 'محظور', 'Blocked'),
      TrustLevel.fraud => tr(context, 'احتيال', 'Fraud'),
    };
  }
}

enum _OwnershipDecision { keep, transfer, cancel }

class _PhoneControllers {
  final TextEditingController text;
  String label;
  bool isPrimary;

  _PhoneControllers({String number = '', this.label = 'mobile', this.isPrimary = false})
      : text = TextEditingController(text: number);

  factory _PhoneControllers.fromContact(ContactPhone phone) {
    return _PhoneControllers(
      number: phone.number,
      label: phone.label,
      isPrimary: phone.isPrimary,
    );
  }

  void dispose() => text.dispose();
}

class _PhoneEditor extends StatelessWidget {
  final _PhoneControllers controllers;
  final bool canRemove;
  final VoidCallback onRemove;
  final VoidCallback onPrimary;

  const _PhoneEditor({
    required this.controllers,
    required this.canRemove,
    required this.onRemove,
    required this.onPrimary,
  });

  @override
  Widget build(BuildContext buildContext) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: controllers.text,
                    keyboardType: TextInputType.phone,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: tr(buildContext, 'رقم الهاتف', 'Phone number'),
                      prefixIcon: const Icon(Icons.phone_outlined),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: tr(buildContext, 'رقم أساسي', 'Primary number'),
                  onPressed: onPrimary,
                  icon: Icon(
                    controllers.isPrimary ? Icons.star : Icons.star_border,
                    color: controllers.isPrimary ? Colors.amber : null,
                  ),
                ),
                if (canRemove)
                  IconButton(
                    tooltip: tr(buildContext, 'إزالة الرقم', 'Remove number'),
                    onPressed: onRemove,
                    icon: const Icon(Icons.remove_circle_outline),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: const <String>['mobile', 'work', 'home', 'whatsapp', 'other'].contains(controllers.label)
                  ? controllers.label
                  : 'other',
              decoration: InputDecoration(labelText: tr(buildContext, 'نوع الرقم', 'Number type')),
              items: <String>['mobile', 'work', 'home', 'whatsapp', 'other']
                  .map(
                    (value) => DropdownMenuItem<String>(
                      value: value,
                      child: Text(_phoneLabel(buildContext, value)),
                    ),
                  )
                  .toList(growable: false),
              onChanged: (value) {
                if (value != null) {
                  controllers.label = value;
                }
              },
            ),
          ],
        ),
      ),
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

class _ChoiceChips extends StatelessWidget {
  final List<String> labels;
  final Set<String> selected;
  final ValueChanged<String> onChanged;

  const _ChoiceChips({required this.labels, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) {
      return Text(tr(context, 'لا توجد خيارات بعد', 'No options yet'));
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: labels
          .map(
            (label) => FilterChip(
              label: Text(label),
              selected: selected.contains(label),
              onSelected: (_) => onChanged(label),
            ),
          )
          .toList(growable: false),
    );
  }
}

class _AvatarPreview extends StatelessWidget {
  final String name;

  const _AvatarPreview({required this.name});

  @override
  Widget build(BuildContext context) {
    final trimmed = name.trim();
    return Center(
      child: CircleAvatar(
        radius: 42,
        child: trimmed.isEmpty
            ? const Icon(Icons.person_outline, size: 38)
            : Text(
                String.fromCharCode(trimmed.runes.first),
                style: Theme.of(context).textTheme.headlineMedium,
              ),
      ),
    );
  }
}

class _TwoColumnFields extends StatelessWidget {
  final Widget first;
  final Widget second;

  const _TwoColumnFields({required this.first, required this.second});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(child: first),
        const SizedBox(width: 10),
        Expanded(child: second),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;

  const _SectionTitle({required this.title});

  @override
  Widget build(BuildContext context) {
    return Text(title, style: Theme.of(context).textTheme.titleMedium);
  }
}
