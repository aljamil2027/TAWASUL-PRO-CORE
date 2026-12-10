enum EntityType { person, organization, place, project, other }

enum TrustLevel { trusted, normal, needsReview, suspicious, blocked, fraud }

enum PhoneChangeType { rename, ownershipTransfer }

String entityTypeValue(EntityType value) => value.name;

EntityType entityTypeFromValue(String? value) {
  return EntityType.values.firstWhere(
    (item) => item.name == value,
    orElse: () => EntityType.person,
  );
}

String trustLevelValue(TrustLevel value) {
  return switch (value) {
    TrustLevel.trusted => 'trusted',
    TrustLevel.normal => 'normal',
    TrustLevel.needsReview => 'needs_review',
    TrustLevel.suspicious => 'suspicious',
    TrustLevel.blocked => 'blocked',
    TrustLevel.fraud => 'fraud',
  };
}

TrustLevel trustLevelFromValue(String? value) {
  return switch (value) {
    'trusted' => TrustLevel.trusted,
    'needs_review' => TrustLevel.needsReview,
    'suspicious' => TrustLevel.suspicious,
    'blocked' => TrustLevel.blocked,
    'fraud' => TrustLevel.fraud,
    _ => TrustLevel.normal,
  };
}

class EntityPhoneRecord {
  final String id;
  final String entityId;
  final String label;
  final String rawNumber;
  final String normalizedE164;
  final bool isPrimary;
  final bool isActive;
  final int position;
  final String createdAtUtc;
  final String updatedAtUtc;

  const EntityPhoneRecord({
    required this.id,
    required this.entityId,
    required this.label,
    required this.rawNumber,
    required this.normalizedE164,
    required this.isPrimary,
    required this.isActive,
    required this.position,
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

  const TagRecord({
    required this.id,
    required this.name,
    required this.slug,
    required this.colorHex,
    required this.iconKey,
    required this.isSystem,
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
  final String organizationName;
  final String jobTitle;
  final String city;
  final String? knownSinceUtc;
  final String? metAt;
  final List<EntityPhoneRecord> phones;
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
    required this.organizationName,
    required this.jobTitle,
    required this.city,
    required this.knownSinceUtc,
    required this.metAt,
    required this.phones,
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

class EntityDraft {
  final EntityType entityType;
  final String displayName;
  final String givenName;
  final String familyName;
  final String nickname;
  final String organizationName;
  final String jobTitle;
  final String city;
  final String notes;
  final String? knownSinceUtc;
  final String? metAt;
  final TrustLevel trustLevel;
  final List<PhoneDraft> phones;
  final List<String> tagNames;
  final List<String> lifeDomainSlugs;

  const EntityDraft({
    required this.displayName,
    this.entityType = EntityType.person,
    this.givenName = '',
    this.familyName = '',
    this.nickname = '',
    this.organizationName = '',
    this.jobTitle = '',
    this.city = '',
    this.notes = '',
    this.knownSinceUtc,
    this.metAt,
    this.trustLevel = TrustLevel.normal,
    this.phones = const <PhoneDraft>[],
    this.tagNames = const <String>[],
    this.lifeDomainSlugs = const <String>[],
  });
}

class PhoneDraft {
  final String label;
  final String rawNumber;
  final bool isPrimary;

  const PhoneDraft({
    this.label = 'mobile',
    required this.rawNumber,
    this.isPrimary = false,
  });
}
