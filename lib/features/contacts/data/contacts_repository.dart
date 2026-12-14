import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/identity_models.dart';
import '../../../core/identity/identity_repository.dart';
import '../../../core/phone/phone_number_normalizer.dart' as phone_normalizer;
import '../domain/contact.dart';

/// Product-facing contact facade over the PIOS identity repository.
class ContactsRepository {
  final IdentityRepository identity;

  ContactsRepository(
    Database database, {
    String defaultCountryCode = '+967',
  }) : identity = IdentityRepository(
          database,
          defaultCountryCode: defaultCountryCode,
        );

  String get defaultCountryCode => identity.defaultCountryCode;

  Future<List<Contact>> search(
    String rawQuery, {
    bool includeArchived = false,
    TrustLevel? trustLevel,
    String? tagId,
  }) async {
    final records = await identity.search(
      rawQuery,
      includeArchived: includeArchived,
      trustLevel: trustLevel,
      tagId: tagId,
    );
    return records.map(Contact.fromRecord).toList(growable: false);
  }

  /// A bounded name-only projection for the dashboard, without list hydration.
  Future<List<Contact>> recentNames() async {
    final rows = await identity.database.query(
      'entities',
      columns: <String>['id', 'display_name'],
      where: 'merged_into_entity_id IS NULL AND is_archived = 0',
      orderBy: 'updated_at_utc DESC, display_name COLLATE NOCASE ASC',
      limit: 3,
    );
    return rows.map((row) => Contact(
      id: row['id'] as String,
      displayName: row['display_name'] as String,
    )).toList(growable: false);
  }

  Future<Contact?> findById(String id) async {
    final record = await identity.findById(id);
    return record == null ? null : Contact.fromRecord(record);
  }

  Future<int> count({bool includeArchived = false}) {
    return identity.count(includeArchived: includeArchived);
  }

  Future<String> create(ContactDraft draft) {
    return identity.create(draft.toEntityDraft());
  }

  Future<void> update(String id, ContactDraft draft, {String? reason}) {
    return identity.update(id, draft.toEntityDraft(), reason: reason);
  }

  Future<void> delete(String id) => identity.archive(id);

  Future<void> archive(String id) => identity.archive(id);

  Future<void> restore(String id) => identity.restore(id);

  Future<EntityPhoneRecord?> findPhoneOwner(String rawNumber) {
    final normalized = phone_normalizer.normalizePhoneNumber(
      rawNumber,
      defaultCountryCode: defaultCountryCode,
    );
    return identity.findPhoneOwner(normalized);
  }

  Future<void> transferPhone({
    required String phoneId,
    required String toEntityId,
    required String reason,
  }) {
    return identity.transferPhone(
      phoneId: phoneId,
      toEntityId: toEntityId,
      reason: reason,
    );
  }

  Future<List<TagRecord>> listTags() => identity.listTags();

  Future<List<LifeDomainRecord>> listLifeDomains() => identity.listLifeDomains();

  Future<List<TimelineEventRecord>> timelineFor(String entityId) => identity.timelineFor(entityId);

  Future<List<TimelineEventRecord>> timelineAll() => identity.timelineAll();

  Future<List<PhoneOwnershipHistoryRecord>> ownershipHistoryFor(String entityId) =>
      identity.ownershipHistoryFor(entityId);

  Future<List<TrustHistoryRecord>> trustHistoryFor(String entityId) =>
      identity.trustHistoryFor(entityId);

  Future<void> setTrustLevel(
    String entityId, {
    required TrustLevel level,
    String reason = '',
    String note = '',
    String changedBy = 'user',
  }) {
    return identity.setTrustLevel(
      entityId,
      level: level,
      reason: reason,
      note: note,
      changedBy: changedBy,
    );
  }

  Future<int> setTrustLevelBatch(
    Iterable<String> entityIds, {
    required TrustLevel level,
    String reason = '',
    String note = '',
    String changedBy = 'user',
  }) => identity.setTrustLevelBatch(
        entityIds,
        level: level,
        reason: reason,
        note: note,
        changedBy: changedBy,
      );

  Future<void> setPhoneStatus({
    required String phoneId,
    required PhoneStatus status,
  }) {
    return identity.setPhoneStatus(phoneId: phoneId, status: status);
  }

  Future<void> addAlias(
    String entityId, {
    required ContactAliasType aliasType,
    required String aliasValue,
    String note = '',
  }) {
    return identity.addAlias(
      entityId,
      aliasType: aliasType,
      aliasValue: aliasValue,
      note: note,
    );
  }

  Future<void> removeAlias(String aliasId) => identity.removeAlias(aliasId);

  Future<void> recordPhoneIdentityChange({
    required String normalizedNumber,
    String? previousEntityId,
    required String previousOwnerName,
    String? currentEntityId,
    required String currentOwnerName,
    String? changedAt,
    String reason = '',
    String source = 'app',
    String notes = '',
  }) {
    return identity.recordPhoneIdentityChange(
      normalizedNumber: normalizedNumber,
      previousEntityId: previousEntityId,
      previousOwnerName: previousOwnerName,
      currentEntityId: currentEntityId,
      currentOwnerName: currentOwnerName,
      changedAt: changedAt,
      reason: reason,
      source: source,
      notes: notes,
    );
  }

  Future<List<PhoneIdentityHistoryRecord>> phoneIdentityHistoryFor(String entityId) =>
      identity.phoneIdentityHistoryFor(entityId);

  Future<List<PhoneIdentityHistoryRecord>> phoneIdentityHistoryForNumber(
    String normalizedNumber,
  ) =>
      identity.phoneIdentityHistoryForNumber(normalizedNumber);

  Future<void> recordCommunication({
    required String entityId,
    required String channel,
    required String title,
  }) {
    return identity.recordCommunication(
      entityId: entityId,
      channel: channel,
      title: title,
    );
  }
}
