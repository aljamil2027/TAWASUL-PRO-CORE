import '../../../core/identity/identity_models.dart';
import '../../../core/phone/phone_number_normalizer.dart' as phone;

class ContactPhone {
  final String? id;
  final String label;
  final String number;
  final bool isPrimary;
  final bool isActive;
  final int position;
  final String normalizedE164;

  const ContactPhone({
    this.id,
    required this.label,
    required this.number,
    this.isPrimary = false,
    this.isActive = true,
    this.position = 0,
    this.normalizedE164 = '',
  });

  String get normalizedNumber =>
      normalizedE164.isEmpty ? phone.normalizePhoneNumber(number) : normalizedE164;

  factory ContactPhone.fromRecord(EntityPhoneRecord record) {
    return ContactPhone(
      id: record.id,
      label: record.label,
      number: record.rawNumber,
      isPrimary: record.isPrimary,
      isActive: record.isActive,
      position: record.position,
      normalizedE164: record.normalizedE164,
    );
  }
}

class Contact {
  final String id;
  final String displayName;
  final String givenName;
  final String familyName;
  final String nickname;
  final String organization;
  final String jobTitle;
  final String city;
  final String category;
  final String notes;
  final List<ContactPhone> phones;
  final List<String> tagNames;
  final List<String> lifeDomainNames;
  final TrustLevel trustLevel;
  final EntityType entityType;
  final bool isArchived;
  final String createdAtUtc;
  final String updatedAtUtc;
  final int revision;

  const Contact({
    required this.id,
    required this.displayName,
    this.givenName = '',
    this.familyName = '',
    this.nickname = '',
    this.organization = '',
    this.jobTitle = '',
    this.city = '',
    this.category = '',
    this.notes = '',
    this.phones = const <ContactPhone>[],
    this.tagNames = const <String>[],
    this.lifeDomainNames = const <String>[],
    this.trustLevel = TrustLevel.normal,
    this.entityType = EntityType.person,
    this.isArchived = false,
    this.createdAtUtc = '',
    this.updatedAtUtc = '',
    this.revision = 1,
  });

  factory Contact.fromRecord(EntityRecord record) {
    final tagNames = record.tags.map((tag) => tag.name).toList(growable: false);
    return Contact(
      id: record.id,
      displayName: record.displayName,
      givenName: record.givenName,
      familyName: record.familyName,
      nickname: record.nickname,
      organization: record.organizationName,
      jobTitle: record.jobTitle,
      city: record.city,
      category: tagNames.isEmpty ? '' : tagNames.first,
      notes: record.notes,
      phones: record.phones.map(ContactPhone.fromRecord).toList(growable: false),
      tagNames: tagNames,
      lifeDomainNames: record.lifeDomains.map((domain) => domain.name).toList(growable: false),
      trustLevel: record.trustLevel,
      entityType: record.entityType,
      isArchived: record.isArchived,
      createdAtUtc: record.createdAtUtc,
      updatedAtUtc: record.updatedAtUtc,
      revision: record.revision,
    );
  }

  String? get primaryPhone {
    for (final phone in phones) {
      if (phone.isActive && phone.isPrimary) {
        return phone.number;
      }
    }
    for (final phone in phones) {
      if (phone.isActive) {
        return phone.number;
      }
    }
    return null;
  }

  ContactDraft toDraft() {
    return ContactDraft(
      displayName: displayName,
      givenName: givenName,
      familyName: familyName,
      nickname: nickname,
      organization: organization,
      jobTitle: jobTitle,
      city: city,
      category: category,
      notes: notes,
      tagNames: tagNames,
      lifeDomainNames: lifeDomainNames,
      trustLevel: trustLevel,
      phones: phones
          .map(
            (phone) => ContactPhoneDraft(
              label: phone.label,
              number: phone.number,
              isPrimary: phone.isPrimary,
            ),
          )
          .toList(growable: false),
    );
  }
}

class ContactDraft {
  final String displayName;
  final String givenName;
  final String familyName;
  final String nickname;
  final String organization;
  final String jobTitle;
  final String city;
  final String category;
  final String notes;
  final List<ContactPhoneDraft> phones;
  final List<String> tagNames;
  final List<String> lifeDomainNames;
  final TrustLevel trustLevel;

  const ContactDraft({
    required this.displayName,
    this.givenName = '',
    this.familyName = '',
    this.nickname = '',
    this.organization = '',
    this.jobTitle = '',
    this.city = '',
    this.category = '',
    this.notes = '',
    this.phones = const <ContactPhoneDraft>[],
    this.tagNames = const <String>[],
    this.lifeDomainNames = const <String>[],
    this.trustLevel = TrustLevel.normal,
  });

  EntityDraft toEntityDraft() {
    final tags = <String>[...tagNames];
    if (category.trim().isNotEmpty && !tags.contains(category.trim())) {
      tags.add(category.trim());
    }
    return EntityDraft(
      displayName: displayName,
      givenName: givenName,
      familyName: familyName,
      nickname: nickname,
      organizationName: organization,
      jobTitle: jobTitle,
      city: city,
      notes: notes,
      trustLevel: trustLevel,
      phones: phones
          .map(
            (phone) => PhoneDraft(
              label: phone.label,
              rawNumber: phone.number,
              isPrimary: phone.isPrimary,
            ),
          )
          .toList(growable: false),
      tagNames: tags,
      lifeDomainSlugs: lifeDomainNames,
    );
  }
}

class ContactPhoneDraft {
  final String label;
  final String number;
  final bool isPrimary;

  const ContactPhoneDraft({
    this.label = 'mobile',
    required this.number,
    this.isPrimary = false,
  });
}

// Kept as a public compatibility function for callers from the Sprint 1 API.
String normalizePhoneNumber(String value) => phone.normalizePhoneNumber(value);
