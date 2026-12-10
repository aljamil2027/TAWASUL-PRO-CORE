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
