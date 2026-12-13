enum EntityType { person, organization, place, project, other }

/// Sprint 1 eight-state contact trust scale.
///
/// The wire values match the `entities.trust_level` CHECK constraint. Legacy
/// six-state values from shipped databases are remapped by
/// [trustLevelFromValue] and by the schema migration so old records land on
/// `unknown` / `needs_follow_up` / `potential_fraud` instead of being
/// misclassified.
enum TrustLevel {
  veryTrusted,
  trusted,
  needsFollowUp,
  unknown,
  suspicious,
  spam,
  blocked,
  potentialFraud,
}

/// Typed phone classification from the Sprint 1 rich phone metadata.
enum PhoneType { personal, work, home, whatsapp, secondary, emergency, fax, unknown }

/// Lifecycle of a stored phone number. Numbers are disabled or archived, never
/// deleted, so their identity history stays intact.
enum PhoneStatus { active, inactive, archived }

/// Alias classification for previous / alternative names.
enum ContactAliasType { previous, alternative }

enum PhoneChangeType { rename, ownershipTransfer }

String entityTypeValue(EntityType value) => value.name;

EntityType entityTypeFromValue(String? value) {
  return EntityType.values.firstWhere(
    (item) => item.name == value,
    orElse: () => EntityType.person,
  );
}

String trustLevelArabicLabel(TrustLevel value) => switch (value) {
      TrustLevel.veryTrusted => 'ثقة جداً',
      TrustLevel.trusted => 'ثقة',
      TrustLevel.unknown => 'غير متأكد منه',
      TrustLevel.suspicious => 'غير ثقة',
      TrustLevel.blocked => 'غير ثقة مطلقاً',
      TrustLevel.needsFollowUp => 'يحتاج متابعة',
      TrustLevel.spam => 'رسائل مزعجة',
      TrustLevel.potentialFraud => 'احتيال محتمل',
    };

String trustLevelValue(TrustLevel value) {
  return switch (value) {
    TrustLevel.veryTrusted => 'very_trusted',
    TrustLevel.trusted => 'trusted',
    TrustLevel.needsFollowUp => 'needs_follow_up',
    TrustLevel.unknown => 'unknown',
    TrustLevel.suspicious => 'suspicious',
    TrustLevel.spam => 'spam',
    TrustLevel.blocked => 'blocked',
    TrustLevel.potentialFraud => 'potential_fraud',
  };
}

TrustLevel trustLevelFromValue(String? value) {
  return switch (value) {
    'very_trusted' => TrustLevel.veryTrusted,
    'trusted' => TrustLevel.trusted,
    'needs_follow_up' => TrustLevel.needsFollowUp,
    'suspicious' => TrustLevel.suspicious,
    'spam' => TrustLevel.spam,
    'blocked' => TrustLevel.blocked,
    'potential_fraud' => TrustLevel.potentialFraud,
    // Legacy v0.3.1 values (also found in stored import snapshots).
    'needs_review' => TrustLevel.needsFollowUp,
    'fraud' => TrustLevel.potentialFraud,
    'normal' => TrustLevel.unknown,
    _ => TrustLevel.unknown,
  };
}

/// Trust levels that increase risk for the contact. Moving a contact into one
/// of these states requires an explicit reason; no code path flags fraud from
/// name similarity alone.
const Set<TrustLevel> riskInducingTrustLevels = <TrustLevel>{
  TrustLevel.suspicious,
  TrustLevel.spam,
  TrustLevel.blocked,
  TrustLevel.potentialFraud,
};

bool trustLevelRequiresReason(TrustLevel level) =>
    riskInducingTrustLevels.contains(level);

/// Maps a stored `trust_level` value onto the Sprint 1 scale. Used when an
/// import rollback re-inserts a snapshot row captured before the upgrade, so
/// legacy values can never violate the widened CHECK constraint.
String migrateLegacyTrustLevelValue(Object? value) {
  return switch (value) {
    'normal' => 'unknown',
    'needs_review' => 'needs_follow_up',
    'fraud' => 'potential_fraud',
    'very_trusted' ||
    'trusted' ||
    'needs_follow_up' ||
    'unknown' ||
    'suspicious' ||
    'spam' ||
    'blocked' ||
    'potential_fraud' =>
      value as String,
    _ => 'unknown',
  };
}

String phoneTypeValue(PhoneType value) => value.name;

PhoneType phoneTypeFromValue(String? value) {
  return PhoneType.values.firstWhere(
    (item) => item.name == value,
    orElse: () => PhoneType.unknown,
  );
}

String phoneStatusValue(PhoneStatus value) => value.name;

PhoneStatus phoneStatusFromValue(String? value) {
  return PhoneStatus.values.firstWhere(
    (item) => item.name == value,
    orElse: () => PhoneStatus.inactive,
  );
}

String contactAliasTypeValue(ContactAliasType value) => value.name;

ContactAliasType contactAliasTypeFromValue(String? value) {
  return ContactAliasType.values.firstWhere(
    (item) => item.name == value,
    orElse: () => ContactAliasType.alternative,
  );
}

/// Derives the typed classification from a legacy free-form label so rows
/// written before Sprint 1 keep their meaning (`mobile` → `personal`).
PhoneType phoneTypeFromLabel(String label) {
  return switch (label.trim().toLowerCase()) {
    'mobile' || 'personal' => PhoneType.personal,
    'work' => PhoneType.work,
    'home' => PhoneType.home,
    'whatsapp' => PhoneType.whatsapp,
    'secondary' => PhoneType.secondary,
    'emergency' => PhoneType.emergency,
    'fax' => PhoneType.fax,
    _ => PhoneType.unknown,
  };
}

/// Legacy `label` wire value for a typed phone, kept so older readers of the
/// `label` column (and its UI switch) stay correct.
String labelForPhoneType(PhoneType type) {
  return switch (type) {
    PhoneType.personal => 'mobile',
    PhoneType.work => 'work',
    PhoneType.home => 'home',
    PhoneType.whatsapp => 'whatsapp',
    PhoneType.secondary => 'secondary',
    PhoneType.emergency => 'emergency',
    PhoneType.fax => 'fax',
    PhoneType.unknown => 'other',
  };
}

class EntityPhoneRecord {
  final String id;
  final String entityId;
  final String label;
  final String rawNumber;
  final String normalizedE164;
  final String countryCode;
  final PhoneType phoneType;
  final String carrier;
  final bool isPrimary;
  final bool isPreferred;
  final bool isActive;
  final PhoneStatus status;
  final int position;
  final String addedAt;
  final String? lastVerifiedAt;
  final String notes;
  final String source;
  final String createdAtUtc;
  final String updatedAtUtc;

  const EntityPhoneRecord({
    required this.id,
    required this.entityId,
    required this.label,
    required this.rawNumber,
    required this.normalizedE164,
    this.countryCode = '',
    this.phoneType = PhoneType.unknown,
    this.carrier = '',
    required this.isPrimary,
    this.isPreferred = false,
    required this.isActive,
    this.status = PhoneStatus.active,
    required this.position,
    this.addedAt = '',
    this.lastVerifiedAt,
    this.notes = '',
    this.source = '',
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });
}

class TagRecord {
  final String id;
  final String name;
  final String slug;
  final String colorHex;
  final String iconKey;
  final bool isSystem;
  final int sortOrder;
  final String? updatedAtUtc;

  const TagRecord({
    required this.id,
    required this.name,
    required this.slug,
    required this.colorHex,
    required this.iconKey,
    required this.isSystem,
    this.sortOrder = 0,
    this.updatedAtUtc,
  });
}

class LifeDomainRecord {
  final String id;
  final String name;
  final String slug;
  final String iconKey;
  final bool isSystem;

  const LifeDomainRecord({
    required this.id,
    required this.name,
    required this.slug,
    required this.iconKey,
    required this.isSystem,
  });
}

class TimelineEventRecord {
  final String id;
  final String entityId;
  final String eventType;
  final String title;
  final String description;
  final String occurredAtUtc;
  final String recordedAtUtc;
  final String source;
  final String? relatedEntityId;
  final bool isVerified;

  const TimelineEventRecord({
    required this.id,
    required this.entityId,
    required this.eventType,
    required this.title,
    required this.description,
    required this.occurredAtUtc,
    required this.recordedAtUtc,
    required this.source,
    required this.relatedEntityId,
    required this.isVerified,
  });
}

class PhoneOwnershipHistoryRecord {
  final String id;
  final String normalizedE164;
  final String entityId;
  final String previousDisplayName;
  final String newDisplayName;
  final PhoneChangeType changeType;
  final String changedAtUtc;
  final String occurredAtUtc;
  final String recordedAtUtc;
  final String reason;

  const PhoneOwnershipHistoryRecord({
    required this.id,
    required this.normalizedE164,
    required this.entityId,
    required this.previousDisplayName,
    required this.newDisplayName,
    required this.changeType,
    required this.changedAtUtc,
    this.occurredAtUtc = '',
    this.recordedAtUtc = '',
    required this.reason,
  });
}

/// Previous or alternative name recorded on a contact profile.
class ContactAliasRecord {
  final String id;
  final String entityId;
  final ContactAliasType aliasType;
  final String aliasValue;
  final String recordedAt;
  final String note;

  const ContactAliasRecord({
    required this.id,
    required this.entityId,
    required this.aliasType,
    required this.aliasValue,
    required this.recordedAt,
    this.note = '',
  });
}

/// One immutable row of the trust audit trail.
class TrustHistoryRecord {
  final String id;
  final String entityId;
  final TrustLevel? oldLevel;
  final TrustLevel newLevel;
  final String changedAt;
  final String reason;
  final String note;
  final String changedBy;

  const TrustHistoryRecord({
    required this.id,
    required this.entityId,
    required this.oldLevel,
    required this.newLevel,
    required this.changedAt,
    this.reason = '',
    this.note = '',
    this.changedBy = 'user',
  });
}

/// Historical ownership transition of one normalized phone number.
class PhoneIdentityHistoryRecord {
  final String id;
  final String normalizedNumber;
  final String? previousEntityId;
  final String previousOwnerName;
  final String? currentEntityId;
  final String currentOwnerName;
  final String changedAt;
  final String reason;
  final String source;
  final String notes;

  const PhoneIdentityHistoryRecord({
    required this.id,
    required this.normalizedNumber,
    required this.previousEntityId,
    required this.previousOwnerName,
    required this.currentEntityId,
    required this.currentOwnerName,
    required this.changedAt,
    this.reason = '',
    this.source = 'app',
    this.notes = '',
  });
}

class EntityRecord {
  final String id;
  final EntityType entityType;
  final String displayName;
  final String searchNormalized;
  final TrustLevel trustLevel;
  final bool isArchived;
  final String notes;
  final String createdAtUtc;
  final String updatedAtUtc;
  final String? deletedAtUtc;
  final int revision;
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
  final String organizationName;
  final String jobTitle;
  final String city;
  final String? knownSinceUtc;
  final String? metAt;
  final List<EntityPhoneRecord> phones;
  final List<ContactAliasRecord> aliases;
  final List<TagRecord> tags;
  final List<LifeDomainRecord> lifeDomains;

  const EntityRecord({
    required this.id,
    required this.entityType,
    required this.displayName,
    required this.searchNormalized,
    required this.trustLevel,
    required this.isArchived,
    required this.notes,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    required this.deletedAtUtc,
    required this.revision,
    required this.givenName,
    required this.familyName,
    required this.nickname,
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
    required this.organizationName,
    required this.jobTitle,
    required this.city,
    required this.knownSinceUtc,
    required this.metAt,
    required this.phones,
    this.aliases = const <ContactAliasRecord>[],
    required this.tags,
    required this.lifeDomains,
  });

  String? get primaryPhone {
    for (final phone in phones) {
      if (phone.isActive && phone.isPrimary) {
        return phone.rawNumber;
      }
    }
    for (final phone in phones) {
      if (phone.isActive) {
        return phone.rawNumber;
      }
    }
    return null;
  }

  EntityPhoneRecord? get primaryPhoneRecord {
    for (final phone in phones) {
      if (phone.isActive && phone.isPrimary) {
        return phone;
      }
    }
    for (final phone in phones) {
      if (phone.isActive) {
        return phone;
      }
    }
    return null;
  }
}

/// One previous/alternative name inside an [EntityDraft].
class AliasDraft {
  final ContactAliasType aliasType;
  final String aliasValue;
  final String note;
  final String? recordedAt;

  const AliasDraft({
    required this.aliasType,
    required this.aliasValue,
    this.note = '',
    this.recordedAt,
  });
}

class EntityDraft {
  final EntityType entityType;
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
  final String organizationName;
  final String jobTitle;
  final String city;
  final String notes;
  final String? knownSinceUtc;
  final String? metAt;
  final TrustLevel trustLevel;
  final List<PhoneDraft> phones;
  final List<AliasDraft> aliases;
  final List<String> tagNames;
  final List<String> lifeDomainSlugs;

  const EntityDraft({
    required this.displayName,
    this.entityType = EntityType.person,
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
    this.organizationName = '',
    this.jobTitle = '',
    this.city = '',
    this.notes = '',
    this.knownSinceUtc,
    this.metAt,
    this.trustLevel = TrustLevel.unknown,
    this.phones = const <PhoneDraft>[],
    this.aliases = const <AliasDraft>[],
    this.tagNames = const <String>[],
    this.lifeDomainSlugs = const <String>[],
  });
}

class PhoneDraft {
  final String label;
  final String rawNumber;
  final PhoneType phoneType;
  final String countryCode;
  final String carrier;
  final bool isPrimary;
  final bool isPreferred;
  final String notes;
  final String source;

  const PhoneDraft({
    this.label = 'mobile',
    required this.rawNumber,
    this.phoneType = PhoneType.unknown,
    this.countryCode = '',
    this.carrier = '',
    this.isPrimary = false,
    this.isPreferred = false,
    this.notes = '',
    this.source = '',
  });
}
