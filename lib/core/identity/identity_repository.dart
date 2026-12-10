import 'package:sqflite_sqlcipher/sqflite.dart';

import '../phone/phone_number_normalizer.dart';
import '../storage/database_schema.dart';
import '../text/arabic_text_normalizer.dart';
import 'identity_models.dart';
import 'uuid_value.dart';

class IdentityRepository {
  final Database database;
  final String defaultCountryCode;

  const IdentityRepository(
    this.database, {
    this.defaultCountryCode = '+967',
  });

  Future<List<EntityRecord>> search(
    String rawQuery, {
    bool includeArchived = false,
    TrustLevel? trustLevel,
    String? tagId,
  }) async {
    final query = rawQuery.trim();
    final normalized = ArabicTextNormalizer.normalize(query);
    final where = <String>[];
    final args = <Object?>[];

    if (!includeArchived) {
      where.add('entities.is_archived = 0');
    }
    if (trustLevel != null) {
      where.add('entities.trust_level = ?');
      args.add(trustLevelValue(trustLevel));
    }
    if (tagId != null && tagId.isNotEmpty) {
      where.add('EXISTS (SELECT 1 FROM entity_tags filter_et WHERE filter_et.entity_id = entities.id AND filter_et.tag_id = ?)');
      args.add(tagId);
    }
    if (normalized.isNotEmpty) {
      final searchParts = <String>[];
      if (await DatabaseSchema.hasFts5(database)) {
        final tokens = normalized
            .split(' ')
            .where((token) => token.isNotEmpty)
            .map((token) => '"${token.replaceAll('"', '""')}"')
            .join(' AND ');
        searchParts.add('entities.id IN (SELECT entity_id FROM entities_fts WHERE entities_fts MATCH ?)');
        args.add(tokens);
      } else {
        searchParts.add('entities.id IN (SELECT entity_id FROM entities_search_index WHERE search_text LIKE ?)');
        args.add('%$normalized%');
      }
      final phone = normalizePhoneNumber(query, defaultCountryCode: defaultCountryCode);
      if (phone.isNotEmpty) {
        searchParts.add('entities.id IN (SELECT entity_id FROM entity_phones WHERE normalized_e164 LIKE ? AND is_active = 1)');
        args.add('%$phone%');
      }
      where.add('(${searchParts.join(' OR ')})');
    }

    final rows = await database.query(
      'entities',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args,
      orderBy: 'entities.updated_at_utc DESC, entities.display_name COLLATE NOCASE ASC',
    );
    return _recordsFromRows(rows);
  }

  Future<EntityRecord?> findById(String id) async {
    final rows = await database.query(
      'entities',
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return _recordFromRow(rows.single);
  }

  Future<List<TagRecord>> listTags() async {
    final rows = await database.query('tags', orderBy: 'is_system DESC, name COLLATE NOCASE ASC');
    return rows.map(_tagFromRow).toList(growable: false);
  }

  Future<List<LifeDomainRecord>> listLifeDomains() async {
    final rows = await database.query('life_domains', orderBy: 'is_system DESC, name COLLATE NOCASE ASC');
    return rows.map(_domainFromRow).toList(growable: false);
  }

  Future<int> count({bool includeArchived = false}) async {
    final rows = await database.rawQuery(
      'SELECT COUNT(*) AS count FROM entities WHERE is_archived = ? OR ? = 1',
      <Object?>[includeArchived ? 1 : 0, includeArchived ? 1 : 0],
    );
    return (rows.single['count'] as int?) ?? 0;
  }

  Future<String> create(
    EntityDraft draft, {
    String? occurredAtUtc,
  }) async {
    _validate(draft);
    final id = UuidValue.v4();
    final now = _utcNow();
    final occurred = occurredAtUtc ?? now;
    await database.transaction<void>((transaction) async {
      await _insertEntity(transaction, id, draft, now);
      await _replaceProfile(transaction, id, draft);
      await _replacePhones(transaction, id, draft.phones, now);
      await _syncTags(transaction, id, draft.tagNames, now);
      await _syncDomains(transaction, id, draft.lifeDomainSlugs, now);
      await _insertEvent(
        transaction,
        entityId: id,
        eventType: 'entity_created',
        title: 'إضافة جهة اتصال',
        description: 'تم إنشاء سجل هوية جديد.',
        occurredAtUtc: occurred,
        recordedAtUtc: now,
        source: 'app',
        isVerified: true,
      );
      await _refreshSearchIndex(transaction, id);
    });
    return id;
  }

  Future<void> update(
    String id,
    EntityDraft draft, {
    String? occurredAtUtc,
    String? reason,
  }) async {
    _validate(draft);
    final current = await findById(id);
    if (current == null) {
      throw StateError('Entity $id was not found.');
    }
    final now = _utcNow();
    final occurred = occurredAtUtc ?? now;
    await database.transaction<void>((transaction) async {
      await transaction.update(
        'entities',
        <String, Object?>{
          'entity_type': entityTypeValue(draft.entityType),
          'display_name': draft.displayName.trim(),
          'search_normalized': ArabicTextNormalizer.normalize(draft.displayName),
          'trust_level': trustLevelValue(draft.trustLevel),
          'notes': draft.notes.trim(),
          'updated_at_utc': now,
          'revision': current.revision + 1,
        },
        where: 'id = ?',
        whereArgs: <Object?>[id],
      );
      await _replaceProfile(transaction, id, draft);
      await _replacePhones(transaction, id, draft.phones, now, keepHistory: true);
      await _syncTags(transaction, id, draft.tagNames, now);
      await _syncDomains(transaction, id, draft.lifeDomainSlugs, now);

      if (current.displayName.trim() != draft.displayName.trim()) {
        for (final phone in current.phones.where((item) => item.isActive)) {
          await _insertOwnershipHistory(
            transaction,
            normalizedE164: phone.normalizedE164,
            entityId: id,
            previousDisplayName: current.displayName,
            newDisplayName: draft.displayName.trim(),
            changeType: PhoneChangeType.rename,
            changedAtUtc: now,
            reason: reason ?? 'تعديل اسم الشخص نفسه',
          );
        }
        await _insertEvent(
          transaction,
          entityId: id,
          eventType: 'identity_renamed',
          title: 'تعديل اسم الهوية',
          description: '${current.displayName} ← ${draft.displayName.trim()}',
          occurredAtUtc: occurred,
          recordedAtUtc: now,
          source: 'app',
          isVerified: true,
        );
      }
      if (current.trustLevel != draft.trustLevel) {
        await _insertEvent(
          transaction,
          entityId: id,
          eventType: 'trust_changed',
          title: 'تغيير مستوى الثقة',
          description: trustLevelValue(draft.trustLevel),
          occurredAtUtc: occurred,
          recordedAtUtc: now,
          source: 'app',
          isVerified: true,
        );
      }
      await _refreshSearchIndex(transaction, id);
    });
  }

  Future<EntityPhoneRecord?> findPhoneOwner(String normalizedE164) async {
    final rows = await database.rawQuery(
      '''SELECT entity_phones.*, entities.display_name FROM entity_phones INNER JOIN entities ON entities.id = entity_phones.entity_id WHERE entity_phones.normalized_e164 = ? AND entity_phones.is_active = 1 LIMIT 1''',
      <Object?>[normalizedE164],
    );
    return rows.isEmpty ? null : _phoneFromRow(rows.single);
  }

  Future<void> transferPhone({
    required String phoneId,
    required String toEntityId,
    required String reason,
    String? occurredAtUtc,
  }) async {
    final now = _utcNow();
    await database.transaction<void>((transaction) async {
      final phoneRows = await transaction.rawQuery(
        '''SELECT entity_phones.*, entities.display_name AS previous_display_name FROM entity_phones INNER JOIN entities ON entities.id = entity_phones.entity_id WHERE entity_phones.id = ? AND entity_phones.is_active = 1 LIMIT 1''',
        <Object?>[phoneId],
      );
      if (phoneRows.isEmpty) {
        throw StateError('The phone number was not found.');
      }
      final phone = phoneRows.single;
      final targetRows = await transaction.query(
        'entities',
        columns: <String>['display_name'],
        where: 'id = ?',
        whereArgs: <Object?>[toEntityId],
        limit: 1,
      );
      if (targetRows.isEmpty) {
        throw StateError('The destination entity was not found.');
      }
      final previousEntityId = phone['entity_id'] as String;
      if (previousEntityId == toEntityId) {
        return;
      }
      final previousName = phone['previous_display_name'] as String? ?? '';
      final newName = targetRows.single['display_name'] as String? ?? '';
      final duplicateRows = await transaction.query(
        'entity_phones',
        where: 'entity_id = ? AND normalized_e164 = ? AND is_active = 1 AND id != ?',
        whereArgs: <Object?>[toEntityId, phone['normalized_e164'], phoneId],
        limit: 1,
      );
      await transaction.update(
        'entity_phones',
        duplicateRows.isEmpty
            ? <String, Object?>{
                'entity_id': toEntityId,
                'updated_at_utc': now,
                'position': 0,
              }
            : <String, Object?>{
                'is_active': 0,
                'updated_at_utc': now,
              },
        where: 'id = ?',
        whereArgs: <Object?>[phoneId],
      );
      await _insertOwnershipHistory(
        transaction,
        normalizedE164: phone['normalized_e164'] as String,
        entityId: toEntityId,
        previousDisplayName: previousName,
        newDisplayName: newName,
        changeType: PhoneChangeType.ownershipTransfer,
        changedAtUtc: now,
        reason: reason,
      );
      await _insertEvent(
        transaction,
        entityId: previousEntityId,
        eventType: 'phone_ownership_transferred',
        title: 'نقل ملكية رقم',
        description: '$previousName → $newName',
        occurredAtUtc: occurredAtUtc ?? now,
        recordedAtUtc: now,
        source: 'app',
        relatedEntityId: toEntityId,
        isVerified: true,
      );
      await _insertEvent(
        transaction,
        entityId: toEntityId,
        eventType: 'phone_ownership_received',
        title: 'استلام ملكية رقم',
        description: 'تم نقل الرقم بعد تأكيد المستخدم.',
        occurredAtUtc: occurredAtUtc ?? now,
        recordedAtUtc: now,
        source: 'app',
        relatedEntityId: previousEntityId,
        isVerified: true,
      );
      await _touchEntity(transaction, previousEntityId, now);
      await _touchEntity(transaction, toEntityId, now);
      await _refreshSearchIndex(transaction, previousEntityId);
      await _refreshSearchIndex(transaction, toEntityId);
    });
  }

  Future<void> archive(String id) async {
    await _setArchived(id, true);
  }

  Future<void> restore(String id) async {
    await _setArchived(id, false);
  }

  Future<void> recordCommunication({
    required String entityId,
    required String channel,
    required String title,
  }) async {
    final now = _utcNow();
    await _insertEvent(
      database,
      entityId: entityId,
      eventType: 'communication_$channel',
      title: title,
      description: 'فتح قناة التواصل بعد تأكيد المستخدم.',
      occurredAtUtc: now,
      recordedAtUtc: now,
      source: 'human_in_the_loop',
      isVerified: true,
    );
  }

  Future<List<TimelineEventRecord>> timelineFor(String entityId) async {
    final rows = await database.query(
      'timeline_events',
      where: 'entity_id = ?',
      whereArgs: <Object?>[entityId],
      orderBy: 'occurred_at_utc DESC, recorded_at_utc DESC',
    );
    return rows.map(_eventFromRow).toList(growable: false);
  }

  Future<List<TimelineEventRecord>> timelineAll() async {
    final rows = await database.query(
      'timeline_events',
      orderBy: 'occurred_at_utc DESC, recorded_at_utc DESC',
    );
    return rows.map(_eventFromRow).toList(growable: false);
  }

  Future<List<PhoneOwnershipHistoryRecord>> ownershipHistoryFor(String entityId) async {
    final rows = await database.query(
      'phone_ownership_history',
      where: 'entity_id = ?',
      whereArgs: <Object?>[entityId],
      orderBy: 'changed_at_utc DESC',
    );
    return rows.map(_historyFromRow).toList(growable: false);
  }

  Future<List<EntityRecord>> _recordsFromRows(List<Map<String, Object?>> rows) async {
    final records = <EntityRecord>[];
    for (final row in rows) {
      records.add(await _recordFromRow(row));
    }
    return records;
  }

  Future<EntityRecord> _recordFromRow(Map<String, Object?> row) async {
    final id = row['id'] as String;
    final profileRows = await database.query(
      'person_profiles',
      where: 'entity_id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    final phoneRows = await database.query(
      'entity_phones',
      where: 'entity_id = ?',
      whereArgs: <Object?>[id],
      orderBy: 'position ASC, id ASC',
    );
    final tagRows = await database.rawQuery(
      '''SELECT tags.* FROM tags INNER JOIN entity_tags ON entity_tags.tag_id = tags.id WHERE entity_tags.entity_id = ? ORDER BY tags.name COLLATE NOCASE ASC''',
      <Object?>[id],
    );
    final domainRows = await database.rawQuery(
      '''SELECT life_domains.* FROM life_domains INNER JOIN entity_life_domains ON entity_life_domains.life_domain_id = life_domains.id WHERE entity_life_domains.entity_id = ? ORDER BY life_domains.name COLLATE NOCASE ASC''',
      <Object?>[id],
    );
    final profile = profileRows.isEmpty ? const <String, Object?>{} : profileRows.single;
    return EntityRecord(
      id: id,
      entityType: entityTypeFromValue(row['entity_type'] as String?),
      displayName: row['display_name'] as String? ?? '',
      searchNormalized: row['search_normalized'] as String? ?? '',
      trustLevel: trustLevelFromValue(row['trust_level'] as String?),
      isArchived: (row['is_archived'] as int? ?? 0) == 1,
      notes: row['notes'] as String? ?? '',
      createdAtUtc: row['created_at_utc'] as String? ?? '',
      updatedAtUtc: row['updated_at_utc'] as String? ?? '',
      deletedAtUtc: row['deleted_at_utc'] as String?,
      revision: row['revision'] as int? ?? 1,
      givenName: profile['given_name'] as String? ?? '',
      familyName: profile['family_name'] as String? ?? '',
      nickname: profile['nickname'] as String? ?? '',
      organizationName: profile['organization_name'] as String? ?? '',
      jobTitle: profile['job_title'] as String? ?? '',
      city: profile['city'] as String? ?? '',
      knownSinceUtc: profile['known_since_utc'] as String?,
      metAt: profile['met_at'] as String?,
      phones: phoneRows.map(_phoneFromRow).toList(growable: false),
      tags: tagRows.map(_tagFromRow).toList(growable: false),
      lifeDomains: domainRows.map(_domainFromRow).toList(growable: false),
    );
  }

  Future<void> _insertEntity(dynamic executor, String id, EntityDraft draft, String now) async {
    await executor.insert('entities', <String, Object?>{
      'id': id,
      'entity_type': entityTypeValue(draft.entityType),
      'display_name': draft.displayName.trim(),
      'search_normalized': ArabicTextNormalizer.normalize(
        '${draft.displayName} ${draft.nickname} ${draft.organizationName} ${draft.city} ${draft.notes}',
      ),
      'trust_level': trustLevelValue(draft.trustLevel),
      'is_archived': 0,
      'notes': draft.notes.trim(),
      'created_at_utc': now,
      'updated_at_utc': now,
      'revision': 1,
    });
  }

  Future<void> _replaceProfile(dynamic executor, String id, EntityDraft draft) async {
    await executor.delete('person_profiles', where: 'entity_id = ?', whereArgs: <Object?>[id]);
    await executor.insert('person_profiles', <String, Object?>{
      'entity_id': id,
      'given_name': draft.givenName.trim(),
      'family_name': draft.familyName.trim(),
      'nickname': draft.nickname.trim(),
      'organization_name': draft.organizationName.trim(),
      'job_title': draft.jobTitle.trim(),
      'city': draft.city.trim(),
      'known_since_utc': draft.knownSinceUtc,
      'met_at': draft.metAt,
    });
  }

  Future<void> _replacePhones(
    dynamic executor,
    String entityId,
    List<PhoneDraft> drafts,
    String now, {
    bool keepHistory = false,
  }) async {
    final valid = drafts
        .where((phone) => normalizePhoneNumber(phone.rawNumber, defaultCountryCode: defaultCountryCode).isNotEmpty)
        .toList(growable: false);
    final existing = (await executor.query(
      'entity_phones',
      where: 'entity_id = ? AND is_active = 1',
      whereArgs: <Object?>[entityId],
    ) as List).cast<Map<String, Object?>>();
    final normalizedValues = valid
        .map((phone) => normalizePhoneNumber(phone.rawNumber, defaultCountryCode: defaultCountryCode))
        .toSet();
    for (final old in existing) {
      if (!normalizedValues.contains(old['normalized_e164'])) {
        await executor.update(
          'entity_phones',
          <String, Object?>{'is_active': 0, 'updated_at_utc': now},
          where: 'id = ?',
          whereArgs: <Object?>[old['id']],
        );
      }
    }
    final requestedPrimary = valid.indexWhere((phone) => phone.isPrimary);
    final primaryIndex = requestedPrimary < 0 ? 0 : requestedPrimary;
    for (var index = 0; index < valid.length; index++) {
      final draft = valid[index];
      final normalized = normalizePhoneNumber(
        draft.rawNumber,
        defaultCountryCode: defaultCountryCode,
      );
      final matching = existing
          .where((Map<String, Object?> row) => row['normalized_e164'] == normalized)
          .toList(growable: false);
      final values = <String, Object?>{
        'label': draft.label.trim().isEmpty ? 'mobile' : draft.label.trim(),
        'raw_number': draft.rawNumber.trim(),
        'normalized_e164': normalized,
        'is_primary': index == primaryIndex ? 1 : 0,
        'is_active': 1,
        'position': index,
        'updated_at_utc': now,
      };
      if (matching.isEmpty) {
        await executor.insert('entity_phones', <String, Object?>{
          'id': UuidValue.v4(),
          'entity_id': entityId,
          'created_at_utc': now,
          ...values,
        });
      } else {
        await executor.update(
          'entity_phones',
          values,
          where: 'id = ?',
          whereArgs: <Object?>[matching.first['id']],
        );
      }
    }
    // The flag is intentionally explicit at the call site: updates preserve
    // the append-only ownership history rather than deleting phone rows.
    if (!keepHistory) {
      return;
    }
  }

  Future<void> _syncTags(dynamic executor, String entityId, List<String> names, String now) async {
    await executor.delete('entity_tags', where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
    final uniqueNames = names.map((name) => name.trim()).where((name) => name.isNotEmpty).toSet();
    for (final name in uniqueNames) {
      final existing = (await executor.query(
        'tags',
        where: 'name = ?',
        whereArgs: <Object?>[name],
        limit: 1,
      ) as List).cast<Map<String, Object?>>();
      String tagId;
      if (existing.isEmpty) {
        tagId = UuidValue.v4();
        await executor.insert('tags', <String, Object?>{
          'id': tagId,
          'name': name,
          'slug': '${_slug(name)}-${tagId.substring(0, 8)}',
          'color_hex': '#0D7A6F',
          'icon_key': 'label',
          'is_system': 0,
          'created_at_utc': now,
        });
      } else {
        tagId = existing.single['id'] as String;
      }
      await executor.insert('entity_tags', <String, Object?>{
        'entity_id': entityId,
        'tag_id': tagId,
      });
    }
  }

  Future<void> _syncDomains(dynamic executor, String entityId, List<String> slugs, String now) async {
    await executor.delete('entity_life_domains', where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
    for (final rawSlug in slugs.map((item) => item.trim()).where((item) => item.isNotEmpty).toSet()) {
      final rows = (await executor.query(
        'life_domains',
        where: 'slug = ? OR name = ?',
        whereArgs: <Object?>[rawSlug, rawSlug],
        limit: 1,
      ) as List).cast<Map<String, Object?>>();
      if (rows.isEmpty) {
        continue;
      }
      await executor.insert('entity_life_domains', <String, Object?>{
        'entity_id': entityId,
        'life_domain_id': rows.single['id'],
      });
    }
  }

  Future<void> _insertEvent(
    dynamic executor, {
    required String entityId,
    required String eventType,
    required String title,
    required String description,
    required String occurredAtUtc,
    required String recordedAtUtc,
    required String source,
    String? relatedEntityId,
    required bool isVerified,
  }) async {
    await executor.insert('timeline_events', <String, Object?>{
      'id': UuidValue.v4(),
      'entity_id': entityId,
      'event_type': eventType,
      'title': title,
      'description': description,
      'occurred_at_utc': occurredAtUtc,
      'recorded_at_utc': recordedAtUtc,
      'source': source,
      'related_entity_id': relatedEntityId,
      'is_verified': isVerified ? 1 : 0,
    });
  }

  Future<void> _insertOwnershipHistory(
    dynamic executor, {
    required String normalizedE164,
    required String entityId,
    required String previousDisplayName,
    required String newDisplayName,
    required PhoneChangeType changeType,
    required String changedAtUtc,
    required String reason,
  }) async {
    await executor.insert('phone_ownership_history', <String, Object?>{
      'id': UuidValue.v4(),
      'normalized_e164': normalizedE164,
      'entity_id': entityId,
      'previous_display_name': previousDisplayName,
      'new_display_name': newDisplayName,
      'change_type': changeType == PhoneChangeType.rename ? 'rename' : 'ownership_transfer',
      'changed_at_utc': changedAtUtc,
      'occurred_at_utc': changedAtUtc,
      'recorded_at_utc': _utcNow(),
      'reason': reason,
    });
  }

  Future<void> _touchEntity(dynamic executor, String id, String now) async {
    await executor.rawUpdate(
      'UPDATE entities SET updated_at_utc = ?, revision = revision + 1 WHERE id = ?',
      <Object?>[now, id],
    );
  }

  Future<void> _setArchived(String id, bool archived) async {
    final now = _utcNow();
    await database.transaction<void>((transaction) async {
      final currentRows = await transaction.query(
        'entities',
        columns: <String>['revision'],
        where: 'id = ?',
        whereArgs: <Object?>[id],
        limit: 1,
      );
      if (currentRows.isEmpty) {
        throw StateError('Entity $id was not found.');
      }
      final changed = await transaction.update(
        'entities',
        <String, Object?>{
          'is_archived': archived ? 1 : 0,
          'deleted_at_utc': null,
          'updated_at_utc': now,
          'revision': (currentRows.single['revision'] as int? ?? 1) + 1,
        },
        where: 'id = ?',
        whereArgs: <Object?>[id],
      );
      if (changed == 0) {
        throw StateError('Entity $id was not found.');
      }
      await _insertEvent(
        transaction,
        entityId: id,
        eventType: archived ? 'entity_archived' : 'entity_restored',
        title: archived ? 'نقل إلى الأرشيف' : 'استعادة من الأرشيف',
        description: archived ? 'تم إخفاء السجل دون حذف نهائي.' : 'تمت استعادة السجل.',
        occurredAtUtc: now,
        recordedAtUtc: now,
        source: 'app',
        isVerified: true,
      );
      await _refreshSearchIndex(transaction, id);
    });
  }

  Future<void> _refreshSearchIndex(dynamic executor, String entityId) async {
    final entityRows = (await executor.query(
      'entities',
      where: 'id = ?',
      whereArgs: <Object?>[entityId],
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    if (entityRows.isEmpty) {
      return;
    }
    final profileRows = (await executor.query(
      'person_profiles',
      where: 'entity_id = ?',
      whereArgs: <Object?>[entityId],
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    final tagRows = (await executor.rawQuery(
      '''SELECT tags.name FROM tags INNER JOIN entity_tags ON entity_tags.tag_id = tags.id WHERE entity_tags.entity_id = ?''',
      <Object?>[entityId],
    ) as List).cast<Map<String, Object?>>();
    final profile = profileRows.isEmpty ? const <String, Object?>{} : profileRows.single;
    final entity = entityRows.single;
    final normalizedDisplayName = ArabicTextNormalizer.normalize(entity['display_name'] as String? ?? '');
    final normalizedNickname = ArabicTextNormalizer.normalize(profile['nickname'] as String? ?? '');
    final normalizedOrganization = ArabicTextNormalizer.normalize(profile['organization_name'] as String? ?? '');
    final normalizedCity = ArabicTextNormalizer.normalize(profile['city'] as String? ?? '');
    final normalizedNotes = ArabicTextNormalizer.normalize(entity['notes'] as String? ?? '');
    final normalizedTags = ArabicTextNormalizer.normalize(tagRows.map((row) => row['name']).join(' '));
    final searchText = '$normalizedDisplayName $normalizedNickname $normalizedOrganization $normalizedCity $normalizedNotes $normalizedTags'.trim();
    if (await DatabaseSchema.hasFts5(executor)) {
      await executor.delete('entities_fts', where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
      await executor.insert('entities_fts', <String, Object?>{
        'entity_id': entityId,
        'display_name': normalizedDisplayName,
        'nickname': normalizedNickname,
        'organization_name': normalizedOrganization,
        'city': normalizedCity,
        'notes': normalizedNotes,
        'tags': normalizedTags,
      });
    } else {
      await executor.insert(
        'entities_search_index',
        <String, Object?>{
          'entity_id': entityId,
          'search_text': searchText,
          'updated_at_utc': _utcNow(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  EntityPhoneRecord _phoneFromRow(Map<String, Object?> row) {
    return EntityPhoneRecord(
      id: row['id'] as String,
      entityId: row['entity_id'] as String? ?? '',
      label: row['label'] as String? ?? 'mobile',
      rawNumber: row['raw_number'] as String? ?? '',
      normalizedE164: row['normalized_e164'] as String? ?? '',
      isPrimary: (row['is_primary'] as int? ?? 0) == 1,
      isActive: (row['is_active'] as int? ?? 0) == 1,
      position: row['position'] as int? ?? 0,
      createdAtUtc: row['created_at_utc'] as String? ?? '',
      updatedAtUtc: row['updated_at_utc'] as String? ?? '',
    );
  }

  TagRecord _tagFromRow(Map<String, Object?> row) {
    return TagRecord(
      id: row['id'] as String,
      name: row['name'] as String? ?? '',
      slug: row['slug'] as String? ?? '',
      colorHex: row['color_hex'] as String? ?? '#0D7A6F',
      iconKey: row['icon_key'] as String? ?? 'label',
      isSystem: (row['is_system'] as int? ?? 0) == 1,
    );
  }

  LifeDomainRecord _domainFromRow(Map<String, Object?> row) {
    return LifeDomainRecord(
      id: row['id'] as String,
      name: row['name'] as String? ?? '',
      slug: row['slug'] as String? ?? '',
      iconKey: row['icon_key'] as String? ?? 'category',
      isSystem: (row['is_system'] as int? ?? 0) == 1,
    );
  }

  TimelineEventRecord _eventFromRow(Map<String, Object?> row) {
    return TimelineEventRecord(
      id: row['id'] as String,
      entityId: row['entity_id'] as String,
      eventType: row['event_type'] as String? ?? '',
      title: row['title'] as String? ?? '',
      description: row['description'] as String? ?? '',
      occurredAtUtc: row['occurred_at_utc'] as String? ?? '',
      recordedAtUtc: row['recorded_at_utc'] as String? ?? '',
      source: row['source'] as String? ?? '',
      relatedEntityId: row['related_entity_id'] as String?,
      isVerified: (row['is_verified'] as int? ?? 0) == 1,
    );
  }

  PhoneOwnershipHistoryRecord _historyFromRow(Map<String, Object?> row) {
    return PhoneOwnershipHistoryRecord(
      id: row['id'] as String,
      normalizedE164: row['normalized_e164'] as String? ?? '',
      entityId: row['entity_id'] as String,
      previousDisplayName: row['previous_display_name'] as String? ?? '',
      newDisplayName: row['new_display_name'] as String? ?? '',
      changeType: row['change_type'] == 'ownership_transfer'
          ? PhoneChangeType.ownershipTransfer
          : PhoneChangeType.rename,
      changedAtUtc: row['changed_at_utc'] as String? ?? '',
      occurredAtUtc: row['occurred_at_utc'] as String? ?? (row['changed_at_utc'] as String? ?? ''),
      recordedAtUtc: row['recorded_at_utc'] as String? ?? '',
      reason: row['reason'] as String? ?? '',
    );
  }

  void _validate(EntityDraft draft) {
    if (draft.displayName.trim().isEmpty) {
      throw ArgumentError.value(draft.displayName, 'displayName', 'A display name is required.');
    }
  }

  String _slug(String value) {
    final normalized = ArabicTextNormalizer.normalize(value).toLowerCase();
    return normalized.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06ff]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
  }

  String _utcNow() => DateTime.now().toUtc().toIso8601String();
}
