import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/identity/uuid_value.dart';
import '../../../core/phone/phone_number_normalizer.dart' as phone_normalizer;
import '../../../core/ui/app_copy.dart';
import '../../../core/ui/contact_initial.dart';
import '../../../core/ui/ltr_text.dart';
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
  late final TextEditingController _fullNameController;
  late final TextEditingController _givenNameController;
  late final TextEditingController _familyNameController;
  late final TextEditingController _middleNameController;
  late final TextEditingController _shortNameController;
  late final TextEditingController _englishNameController;
  late final TextEditingController _nicknameController;
  late final TextEditingController _organizationController;
  late final TextEditingController _jobTitleController;
  late final TextEditingController _cityController;
  late final TextEditingController _regionController;
  late final TextEditingController _countryController;
  late final TextEditingController _addressController;
  late final TextEditingController _emailController;
  late final TextEditingController _websiteController;
  late final TextEditingController _firstMetAtController;
  late final TextEditingController _sourceController;
  late final TextEditingController _birthDateController;
  late final TextEditingController _notesController;
  late final List<_PhoneControllers> _phones;
  final List<AliasDraft> _aliases = <AliasDraft>[];
  final Set<String> _selectedTags = <String>{};
  final Set<String> _selectedDomains = <String>{};
  TrustLevel _trustLevel = TrustLevel.unknown;
  String _gender = '';
  String _avatarPath = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final contact = widget.contact;
    _displayNameController = TextEditingController(text: contact?.displayName ?? '')..addListener(_onNameChanged);
    _fullNameController = TextEditingController(text: contact?.fullName ?? '');
    _givenNameController = TextEditingController(text: contact?.givenName ?? '');
    _familyNameController = TextEditingController(text: contact?.familyName ?? '');
    _middleNameController = TextEditingController(text: contact?.middleName ?? '');
    _shortNameController = TextEditingController(text: contact?.shortName ?? '');
    _englishNameController = TextEditingController(text: contact?.englishName ?? '');
    _nicknameController = TextEditingController(text: contact?.nickname ?? '');
    _organizationController = TextEditingController(text: contact?.organization ?? '');
    _jobTitleController = TextEditingController(text: contact?.jobTitle ?? '');
    _cityController = TextEditingController(text: contact?.city ?? '');
    _regionController = TextEditingController(text: contact?.region ?? '');
    _countryController = TextEditingController(text: contact?.country ?? '');
    _addressController = TextEditingController(text: contact?.address ?? '');
    _emailController = TextEditingController(text: contact?.email ?? '');
    _websiteController = TextEditingController(text: contact?.website ?? '');
    _firstMetAtController = TextEditingController(text: contact?.firstMetAt ?? '');
    _sourceController = TextEditingController(text: contact?.source ?? '');
    _birthDateController = TextEditingController(text: contact?.birthDate ?? '');
    _notesController = TextEditingController(text: contact?.notes ?? '');
    final editablePhones = contact?.editablePhones ?? const <ContactPhone>[];
    _phones = editablePhones.isEmpty
        ? <_PhoneControllers>[_PhoneControllers()]
        : editablePhones.map(_PhoneControllers.fromContact).toList(growable: true);
    if (contact != null) {
      _selectedTags.addAll(contact.tagNames);
      _selectedDomains.addAll(contact.lifeDomainNames);
      _trustLevel = contact.trustLevel;
      _gender = contact.gender ?? '';
      _avatarPath = contact.avatarPath;
      _aliases.addAll(
        contact.aliases.map(
          (alias) => AliasDraft(
            aliasType: alias.aliasType,
            aliasValue: alias.aliasValue,
            note: alias.note,
            recordedAt: alias.recordedAt,
          ),
        ),
      );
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
      _fullNameController,
      _givenNameController,
      _familyNameController,
      _middleNameController,
      _shortNameController,
      _englishNameController,
      _nicknameController,
      _organizationController,
      _jobTitleController,
      _cityController,
      _regionController,
      _countryController,
      _addressController,
      _emailController,
      _websiteController,
      _firstMetAtController,
      _sourceController,
      _birthDateController,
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
            _AvatarPreview(name: _displayNameController.text, avatarPath: _avatarPath),
            const SizedBox(height: 8),
            Center(
              child: OutlinedButton.icon(
                onPressed: _pickAvatar,
                icon: const Icon(Icons.image_outlined),
                label: Text(tr(context, 'اختيار صورة الشخصية', 'Pick profile picture')),
              ),
            ),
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
              error: (error, _) => Text('تعذّر إكمال العملية. حاول مرة أخرى.'),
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
            const SizedBox(height: 12),
            ExpansionTile(
              key: const ValueKey<String>('add-details'),
              title: Text(tr(context, 'إضافة تفاصيل', 'Add details')),
              children: <Widget>[
            TextFormField(
              controller: _fullNameController,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: tr(context, 'الاسم الكامل', 'Full name'),
                prefixIcon: const Icon(Icons.badge_outlined),
              ),
            ),
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: TextFormField(
                controller: _givenNameController,
                decoration: InputDecoration(labelText: tr(context, 'الاسم الأول', 'First name')),
              ),
              second: TextFormField(
                controller: _familyNameController,
                decoration: InputDecoration(labelText: tr(context, 'اسم العائلة', 'Last name')),
              ),
            ),
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: TextFormField(
                controller: _middleNameController,
                decoration: InputDecoration(labelText: tr(context, 'الاسم الأوسط', 'Middle name')),
              ),
              second: TextFormField(
                controller: _shortNameController,
                decoration: InputDecoration(labelText: tr(context, 'الاسم المختصر', 'Short name')),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _englishNameController,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: tr(context, 'الاسم الإنجليزي', 'English name'),
                prefixIcon: const Icon(Icons.translate_outlined),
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
            _SectionTitle(title: tr(context, 'الأسماء السابقة والبديلة', 'Previous and alternative names')),
            const SizedBox(height: 8),
            if (_aliases.isEmpty)
              Text(tr(context, 'لا توجد أسماء بديلة بعد', 'No aliases yet'))
            else
              for (var index = 0; index < _aliases.length; index++)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    leading: Icon(
                      _aliases[index].aliasType == ContactAliasType.previous
                          ? Icons.history
                          : Icons.alternate_email,
                      size: 20,
                    ),
                    title: Text(_aliases[index].aliasValue),
                    subtitle: _aliases[index].note.isEmpty
                        ? null
                        : Text(_aliases[index].note),
                    trailing: IconButton(
                      tooltip: tr(context, 'حذف الاسم البديل', 'Remove alias'),
                      onPressed: () => setState(() => _aliases.removeAt(index)),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                  ),
                ),
            OutlinedButton.icon(
              onPressed: _addAlias,
              icon: const Icon(Icons.add),
              label: Text(tr(context, 'إضافة اسم بديل', 'Add alias')),
            ),
            const SizedBox(height: 20),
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
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: TextFormField(
                controller: _regionController,
                decoration: InputDecoration(labelText: tr(context, 'المنطقة', 'Region')),
              ),
              second: TextFormField(
                controller: _countryController,
                decoration: InputDecoration(labelText: tr(context, 'الدولة', 'Country')),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _addressController,
              decoration: InputDecoration(
                labelText: tr(context, 'العنوان', 'Address'),
                prefixIcon: const Icon(Icons.location_on_outlined),
              ),
            ),
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: DropdownButtonFormField<String>(
                initialValue: _gender,
                decoration: InputDecoration(labelText: tr(context, 'الجنس', 'Gender')),
                items: <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(
                    value: '',
                    child: Text(tr(context, 'غير محدد', 'Unspecified')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'male',
                    child: Text(tr(context, 'ذكر', 'Male')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'female',
                    child: Text(tr(context, 'أنثى', 'Female')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'other',
                    child: Text(tr(context, 'آخر', 'Other')),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _gender = value);
                  }
                },
              ),
              second: TextFormField(
                controller: _birthDateController,
                keyboardType: TextInputType.datetime,
                decoration: InputDecoration(
                  labelText: tr(context, 'تاريخ الميلاد', 'Birth date'),
                  hintText: 'YYYY-MM-DD',
                ),
              ),
            ),
            const SizedBox(height: 20),
            _SectionTitle(title: tr(context, 'البيانات الرقمية', 'Digital details')),
            const SizedBox(height: 8),
            _TwoColumnFields(
              first: TextFormField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: tr(context, 'البريد الإلكتروني', 'Email')),
              ),
              second: TextFormField(
                controller: _websiteController,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: tr(context, 'الموقع الإلكتروني', 'Website')),
              ),
            ),
            const SizedBox(height: 12),
            _TwoColumnFields(
              first: TextFormField(
                controller: _firstMetAtController,
                keyboardType: TextInputType.datetime,
                decoration: InputDecoration(
                  labelText: tr(context, 'أول لقاء', 'First met'),
                  hintText: 'YYYY-MM-DD',
                ),
              ),
              second: TextFormField(
                controller: _sourceController,
                decoration: InputDecoration(labelText: tr(context, 'المصدر', 'Source')),
              ),
            ),
            const SizedBox(height: 18),
            _SectionTitle(title: tr(context, 'مجال الحياة', 'Life domain')),
            const SizedBox(height: 8),
            domains.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Text('تعذّر إكمال العملية. حاول مرة أخرى.'),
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
                      child: Text(trustLevelLabel(context, level)),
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
              ],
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

  /// Picks an image with the already-bundled file picker and copies it into
  /// the private databases directory so the stored `avatar_path` survives
  /// cache cleanup (no new dependencies required).
  Future<void> _pickAvatar() async {
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.image);
      if (result == null || result.files.isEmpty) {
        return;
      }
      final pickedPath = result.files.single.path;
      if (pickedPath == null || pickedPath.isEmpty) {
        return;
      }
      final databaseDirectory = await sqlcipher.getDatabasesPath();
      final avatarsDirectory = Directory(path.join(databaseDirectory, 'avatars'));
      await avatarsDirectory.create(recursive: true);
      final extension = path.extension(pickedPath);
      final target = File(
        path.join(avatarsDirectory.path, '${UuidValue.v4()}$extension'),
      );
      await File(pickedPath).copy(target.path);
      if (mounted) {
        setState(() => _avatarPath = target.path);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذّر إكمال العملية. حاول مرة أخرى.')),
        );
      }
    }
  }

  Future<void> _addAlias() async {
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
              child: Text(tr(builderContext, 'إضافة', 'Add')),
            ),
          ],
        ),
      ),
    );
    final value = valueController.text.trim();
    final note = noteController.text.trim();
    valueController.dispose();
    noteController.dispose();
    if (saved != true || !mounted) {
      return;
    }
    if (value.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr(context, 'اكتب الاسم البديل أولاً', 'Enter the alias value first')),
        ),
      );
      return;
    }
    setState(() {
      _aliases.add(
        AliasDraft(aliasType: aliasType, aliasValue: value, note: note),
      );
    });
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
      fullName: _fullNameController.text,
      givenName: _givenNameController.text,
      familyName: _familyNameController.text,
      middleName: _middleNameController.text,
      shortName: _shortNameController.text,
      englishName: _englishNameController.text,
      nickname: _nicknameController.text,
      organization: _organizationController.text,
      jobTitle: _jobTitleController.text,
      city: _cityController.text,
      region: _regionController.text,
      country: _countryController.text,
      address: _addressController.text,
      email: _emailController.text,
      website: _websiteController.text,
      firstMetAt: _firstMetAtController.text,
      source: _sourceController.text,
      birthDate: _birthDateController.text,
      gender: _gender.isEmpty ? null : _gender,
      avatarPath: _avatarPath,
      notes: _notesController.text,
      trustLevel: _trustLevel,
      tagNames: _selectedTags.toList(growable: false),
      lifeDomainNames: _selectedDomains.toList(growable: false),
      aliases: _aliases.toList(growable: false),
      phones: _phones
          .map(
            (phone) => ContactPhoneDraft(
              label: labelForPhoneType(phone.phoneType),
              number: phone.text.text,
              phoneType: phone.phoneType,
              isPrimary: phone.isPrimary,
            ),
          )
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
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
      if (widget.contact != null) {
        ref.invalidate(contactDetailProvider(widget.contact!.id));
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذّر إكمال العملية. حاول مرة أخرى.')));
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
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              tr(
                context,
                'هل هذا تعديل اسم لنفس الشخص أم انتقال الرقم لشخص جديد؟',
                'Is this a rename of the same person or a transfer to a new person?',
              ),
            ),
            const SizedBox(height: 8),
            // The conflicting number renders LTR inside the Arabic dialog.
            LtrText(normalized),
          ],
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
}

enum _OwnershipDecision { keep, transfer, cancel }

class _PhoneControllers {
  final TextEditingController text;
  PhoneType phoneType;
  bool isPrimary;

  _PhoneControllers({
    String number = '',
    this.phoneType = PhoneType.personal,
    this.isPrimary = false,
  }) : text = TextEditingController(text: number);

  factory _PhoneControllers.fromContact(ContactPhone phone) {
    return _PhoneControllers(
      number: phone.number,
      phoneType: phone.phoneType == PhoneType.unknown
          ? phoneTypeFromLabel(phone.label)
          : phone.phoneType,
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
            DropdownButtonFormField<PhoneType>(
              initialValue: controllers.phoneType,
              decoration: InputDecoration(labelText: tr(buildContext, 'نوع الرقم', 'Number type')),
              items: PhoneType.values
                  .map(
                    (type) => DropdownMenuItem<PhoneType>(
                      value: type,
                      child: Text(phoneTypeLabel(buildContext, type)),
                    ),
                  )
                  .toList(growable: false),
              onChanged: (value) {
                if (value != null) {
                  controllers.phoneType = value;
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ChoiceChips extends StatelessWidget {
  final List<String> labels;
  final Set<String> selected;
  final ValueChanged<String> onChanged;

  const _ChoiceChips({
    required this.labels,
    required this.selected,
    required this.onChanged,
  });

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
  final String avatarPath;

  const _AvatarPreview({required this.name, required this.avatarPath});

  @override
  Widget build(BuildContext context) {
    final avatarFile = avatarPath.trim();
    if (avatarFile.isNotEmpty && File(avatarFile).existsSync()) {
      return Center(
        child: CircleAvatar(
          radius: 42,
          backgroundImage: FileImage(File(avatarFile)),
        ),
      );
    }
    return Center(
      child: CircleAvatar(
        radius: 42,
        child: ContactInitial(name,
          iconSize: 38, style: Theme.of(context).textTheme.headlineMedium),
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
