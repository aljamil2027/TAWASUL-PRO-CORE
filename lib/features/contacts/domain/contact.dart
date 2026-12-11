import '../../../core/identity/identity_models.dart';
import '../../../core/phone/phone_number_normalizer.dart' as phone;

class ContactPhone {
  final String? id;
  final String label;
  final String number;
  final PhoneType phoneType;
  final PhoneStatus status;
  final String carrier;
  final bool isPrimary;
  final bool isPreferred;
  final bool isActive;
  final int position;
  final String normalizedE164;
  final String notes;

  const ContactPhone({
    this.id,
    required this.label,
    required this.number,
    this.phoneType = PhoneType.unknown,
    this.status = PhoneStatus.active,
    this.carrier = '',
    this.isPrimary = false,
    this.isPreferred = false,
    this.isActive = true,
    this.position = 0,
    this.normalizedE164 = '',
    this.notes = '',
  });

  String get normalizedNumber =>
      normalizedE164.isEmpty ? phone.normalizePhoneNumber(number) : normalizedE164;

  factory ContactPhone.fromRecord(EntityPhoneRecord record) {
    return ContactPhone(
      id: record.id,
      label: record.label,
      number: record.rawNumber,
      phoneType: record.phoneType,
      status: record.status,
      carrier: record.carrier,
      isPrimary: record.isPrimary,
      isPreferred: record.isPreferred,
      isActive: record.isActive,
      position: record.position,
      normalizedE164: record.normalizedE164,
      notes: record.notes,
    );
  }
}

class Contact {
  final String id;
  final String displayName;
  final String givenName;
  final String familyName;
  final String nickname;
  final String fullName;
  final String middleName;
  final String shortName;
  final String englishName;
  final String avatarPath;
  final String? gender;
  final String? birthDate;
  final String region;
  final String country;
  final String address;
  final String email;
  final String website;
  final String? firstMetAt;
  final String source;
  final String organization;
  final String jobTitle;
  final String city;
  final String category;
  final String notes;
  final List<ContactPhone> phones;
  final List<ContactAliasRecord> aliases;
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
    this.fullName = '',
    this.middleName = '',
    this.shortName = '',
    this.englishName = '',
    this.avatarPath = '',
    this.gender,
    this.birthDate,
    this.region = '',
    this.country = '',
    this.address = '',
    this.email = '',
    this.website = '',
    this.firstMetAt,
    this.source = '',
    this.organization = '',
    this.jobTitle = '',
    this.city = '',
    this.category = '',
    this.notes = '',
    this.phones = const <ContactPhone>[],
    this.aliases = const <ContactAliasRecord>[],
    this.tagNames = const <String>[],
    this.lifeDomainNames = const <String>[],
    this.trustLevel = TrustLevel.unknown,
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
      fullName: record.fullName,
      middleName: record.middleName,
      shortName: record.shortName,
      englishName: record.englishName,
      avatarPath: record.avatarPath,
      gender: record.gender,
      birthDate: record.birthDate,
      region: record.region,
      country: record.country,
      address: record.address,
      email: record.email,
      website: record.website,
      firstMetAt: record.firstMetAt,
      source: record.source,
      organization: record.organizationName,
      jobTitle: record.jobTitle,
      city: record.city,
      category: tagNames.isEmpty ? '' : tagNames.first,
      notes: record.notes,
      phones: record.phones.map(ContactPhone.fromRecord).toList(growable: false),
      aliases: record.aliases,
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

  /// Phones shown in the edit form: active numbers only. Disabled and
  /// archived numbers stay on the profile, managed from its phone section.
  List<ContactPhone> get editablePhones => phones
      .where((item) => item.isActive)
      .toList(growable: false);

  ContactDraft toDraft() {
    return ContactDraft(
      displayName: displayName,
      givenName: givenName,
      familyName: familyName,
      nickname: nickname,
      fullName: fullName,
      middleName: middleName,
      shortName: shortName,
      englishName: englishName,
      avatarPath: avatarPath,
      gender: gender,
      birthDate: birthDate,
      region: region,
      country: country,
      address: address,
      email: email,
      website: website,
      firstMetAt: firstMetAt,
      source: source,
      organization: organization,
      jobTitle: jobTitle,
      city: city,
      category: category,
      notes: notes,
      tagNames: tagNames,
      lifeDomainNames: lifeDomainNames,
      trustLevel: trustLevel,
      aliases: aliases
          .map(
            (alias) => AliasDraft(
              aliasType: alias.aliasType,
              aliasValue: alias.aliasValue,
              note: alias.note,
              recordedAt: alias.recordedAt,
            ),
          )
          .toList(growable: false),
      phones: editablePhones
          .map(
            (phone) => ContactPhoneDraft(
              label: phone.label,
              number: phone.number,
              phoneType: phone.phoneType,
              carrier: phone.carrier,
              isPrimary: phone.isPrimary,
              isPreferred: phone.isPreferred,
              notes: phone.notes,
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
  final String fullName;
  final String middleName;
  final String shortName;
  final String englishName;
  final String avatarPath;
  final String? gender;
  final String? birthDate;
  final String region;
  final String country;
  final String address;
  final String email;
  final String website;
  final String? firstMetAt;
  final String source;
  final String organization;
  final String jobTitle;
  final String city;
  final String category;
  final String notes;
  final List<ContactPhoneDraft> phones;
  final List<AliasDraft> aliases;
  final List<String> tagNames;
  final List<String> lifeDomainNames;
  final TrustLevel trustLevel;

  const ContactDraft({
    required this.displayName,
    this.givenName = '',
    this.familyName = '',
    this.nickname = '',
    this.fullName = '',
    this.middleName = '',
    this.shortName = '',
    this.englishName = '',
    this.avatarPath = '',
    this.gender,
    this.birthDate,
    this.region = '',
    this.country = '',
    this.address = '',
    this.email = '',
    this.website = '',
    this.firstMetAt,
    this.source = '',
    this.organization = '',
    this.jobTitle = '',
    this.city = '',
    this.category = '',
    this.notes = '',
    this.phones = const <ContactPhoneDraft>[],
    this.aliases = const <AliasDraft>[],
    this.tagNames = const <String>[],
    this.lifeDomainNames = const <String>[],
    this.trustLevel = TrustLevel.unknown,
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
      fullName: fullName,
      middleName: middleName,
      shortName: shortName,
      englishName: englishName,
      avatarPath: avatarPath,
      gender: gender,
      birthDate: birthDate,
      region: region,
      country: country,
      address: address,
      email: email,
      website: website,
      firstMetAt: firstMetAt,
      source: source,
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
              phoneType: phone.phoneType,
              carrier: phone.carrier,
              isPrimary: phone.isPrimary,
              isPreferred: phone.isPreferred,
              notes: phone.notes,
            ),
          )
          .toList(growable: false),
      aliases: aliases,
      tagNames: tags,
      lifeDomainSlugs: lifeDomainNames,
    );
  }
}

class ContactPhoneDraft {
  final String label;
  final String number;
  final PhoneType phoneType;
  final String carrier;
  final bool isPrimary;
  final bool isPreferred;
  final String notes;

  const ContactPhoneDraft({
    this.label = 'mobile',
    required this.number,
    this.phoneType = PhoneType.unknown,
    this.carrier = '',
    this.isPrimary = false,
    this.isPreferred = false,
    this.notes = '',
  });
}

// Kept as a public compatibility function for callers from the Sprint 1 API.
String normalizePhoneNumber(String value) => phone.normalizePhoneNumber(value);
