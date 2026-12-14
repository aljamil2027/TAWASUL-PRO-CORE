import 'package:sqflite_sqlcipher/sqflite.dart';

import '../phone/phone_intelligence_engine.dart';
import '../phone/phone_number_normalizer.dart';
import '../storage/database_schema.dart';
import '../storage/search_index_sync.dart';
import '../text/arabic_text_normalizer.dart';
import 'identity_models.dart';
import 'tag_slugger.dart';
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

    where.add('entities.merged_into_entity_id IS NULL');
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
      where: 'id = ? AND merged_into_entity_id IS NULL',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return _recordFromRow(rows.single);
  }

  Future<List<TagRecord>> listTags() async {
    final rows = await database.query('tags', orderBy: 'is_system DESC, sort_order ASC, name COLLATE NOCASE ASC');
    return rows.map(_tagFromRow).toList(growable: false);
  }

  Future<List<LifeDomainRecord>> listLifeDomains() async {
    final rows = await database.query('life_domains', orderBy: 'is_system DESC, name COLLATE NOCASE ASC');
    return rows.map(_domainFromRow).toList(growable: false);
  }

  Future<int> count({bool includeArchived = false}) async {
    final rows = await database.rawQuery(
      'SELECT COUNT(*) AS count FROM entities WHERE merged_into_entity_id IS NULL AND (is_archived = ? OR ? = 1)',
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
      await _replaceAliases(transaction, id, draft.aliases, now);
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
      await _replaceAliases(transaction, id, draft.aliases, now);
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
        await _insertTrustHistory(
          transaction,
          entityId: id,
          oldLevel: current.trustLevel,
          newLevel: draft.trustLevel,
          changedAt: now,
          reason: reason ?? 'تعديل بيانات جهة الاتصال من نموذج التحرير',
          changedBy: 'app',
        );
        await _insertEvent(
          transaction,
          entityId: id,
          eventType: 'trust_changed',
          title: 'تغيير مستوى الثقة',
          description:
              '${trustLevelValue(current.trustLevel)} → ${trustLevelValue(draft.trustLevel)}',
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
      '''SELECT entity_phones.*, entities.display_name FROM entity_phones INNER JOIN entities ON entities.id = entity_phones.entity_id WHERE entity_phones.normalized_e164 = ? AND entity_phones.is_active = 1 AND entities.merged_into_entity_id IS NULL''',
      <Object?>[normalizedE164],
    );
    final engine = PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode);
    if (!engine.classify(normalizedE164).plausible) return null;
    for (final row in rows) {
      if (engine.classify(row['raw_number'] as String).plausible) return _phoneFromRow(row);
    }
    return null;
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
        '''SELECT entity_phones.*, entities.display_name AS previous_display_name FROM entity_phones INNER JOIN entities ON entities.id = entity_phones.entity_id WHERE entity_phones.id = ? AND entity_phones.is_active = 1 AND entities.merged_into_entity_id IS NULL LIMIT 1''',
        <Object?>[phoneId],
      );
      if (phoneRows.isEmpty) {
        throw StateError('The phone number was not found.');
      }
      final phone = phoneRows.single;
      final targetRows = await transaction.query(
        'entities',
        columns: <String>['display_name'],
        where: 'id = ? AND merged_into_entity_id IS NULL',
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
      // Mirror the transfer into the Sprint 1 per-number identity chain so
      // ownership history is queryable by normalized number as well.
      await _insertPhoneIdentityHistory(
        transaction,
        normalizedNumber: phone['normalized_e164'] as String,
        previousEntityId: previousEntityId,
        previousOwnerName: previousName,
        currentEntityId: toEntityId,
        currentOwnerName: newName,
        changedAt: now,
        reason: reason,
        source: 'app',
        notes: '',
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
    final ids = await _historyEntityIds(entityId);
    final placeholders = List<String>.filled(ids.length, '?').join(', ');
    final rows = await database.query(
      'timeline_events',
      where: 'entity_id IN ($placeholders)',
      whereArgs: ids,
      orderBy: 'occurred_at_utc DESC, recorded_at_utc DESC',
    );
    return rows.map(_eventFromRow).toList(growable: false);
  }

  Future<List<TimelineEventRecord>> timelineAll() async {
    final rows = await database.query(
      'timeline_events',
      where: 'entity_id IN (SELECT id FROM entities WHERE merged_into_entity_id IS NULL)',
      orderBy: 'occurred_at_utc DESC, recorded_at_utc DESC',
    );
    return rows.map(_eventFromRow).toList(growable: false);
  }

  Future<List<PhoneOwnershipHistoryRecord>> ownershipHistoryFor(String entityId) async {
    final ids = await _historyEntityIds(entityId);
    final placeholders = List<String>.filled(ids.length, '?').join(', ');
    final rows = await database.query(
      'phone_ownership_history',
      where: 'entity_id IN ($placeholders)',
      whereArgs: ids,
      orderBy: 'changed_at_utc DESC',
    );
    return rows.map(_historyFromRow).toList(growable: false);
  }

  /// Full immutable trust audit for one contact, newest first.
  Future<List<TrustHistoryRecord>> trustHistoryFor(String entityId) async {
    final ids = await _historyEntityIds(entityId);
    final placeholders = List<String>.filled(ids.length, '?').join(', ');
    final rows = await database.query(
      'contact_trust_history',
      where: 'entity_id IN ($placeholders)',
      whereArgs: ids,
      orderBy: 'changed_at DESC, rowid DESC',
    );
    return rows.map(_trustHistoryFromRow).toList(growable: false);
  }

  /// Explicit, user-driven trust transition.
  ///
  /// Moving a contact into a risk-inducing state (suspicious, spam, blocked,
  /// potential fraud) requires a non-empty reason. Every accepted change writes
  /// one immutable `contact_trust_history` row plus a timeline event inside a
  /// single transaction. Nothing here flags fraud automatically — trust only
  /// changes when the user asks for it.
  Future<void> setTrustLevel(
    String entityId, {
    required TrustLevel level,
    String reason = '',
    String note = '',
    String changedBy = 'user',
    String? occurredAtUtc,
  }) async {
    final trimmedReason = reason.trim();
    if (trustLevelRequiresReason(level) && trimmedReason.isEmpty) {
      throw ArgumentError.value(
        reason,
        'reason',
        'A reason is required when moving a contact into a risk-inducing trust level.',
      );
    }
    final now = _utcNow();
    await database.transaction<void>((transaction) async {
      final currentRows = await transaction.query(
        'entities',
        columns: <String>['trust_level', 'revision'],
        where: 'id = ? AND merged_into_entity_id IS NULL AND is_archived = 0',
        whereArgs: <Object?>[entityId],
        limit: 1,
      );
      if (currentRows.isEmpty) {
        throw StateError('Active entity was not found.');
      }
      final currentLevel =
          trustLevelFromValue(currentRows.single['trust_level'] as String?);
      if (currentLevel == level) {
        return;
      }
      final changed = await transaction.update(
        'entities',
        <String, Object?>{
          'trust_level': trustLevelValue(level),
          'updated_at_utc': now,
          'revision': (currentRows.single['revision'] as int? ?? 1) + 1,
        },
        where: 'id = ?',
        whereArgs: <Object?>[entityId],
      );
      if (changed == 0) {
        throw StateError('Entity $entityId was not found.');
      }
      await _insertTrustHistory(
        transaction,
        entityId: entityId,
        oldLevel: currentLevel,
        newLevel: level,
        changedAt: now,
        reason: trimmedReason,
        note: note.trim(),
        changedBy: changedBy,
      );
      await _insertEvent(
        transaction,
        entityId: entityId,
        eventType: 'trust_changed',
        title: 'تغيير مستوى الثقة',
        description:
            '${trustLevelValue(currentLevel)} → ${trustLevelValue(level)}${trimmedReason.isEmpty ? '' : '\n$trimmedReason'}',
        occurredAtUtc: occurredAtUtc ?? now,
        recordedAtUtc: now,
        source: 'app',
        isVerified: true,
      );
      await SearchIndexSynchronizer.refresh(transaction, <String>[entityId]);
    });
  }

  /// Applies a user-confirmed trust transition in bounded transactions.
  /// Merged and archived entities are deliberately excluded.
  Future<int> setTrustLevelBatch(
    Iterable<String> entityIds, {
    required TrustLevel level,
    String reason = '',
    String note = '',
    String changedBy = 'user',
  }) async {
    final ids = entityIds.toSet().toList(growable: false);
    if (trustLevelRequiresReason(level) && reason.trim().isEmpty) {
      throw ArgumentError.value(reason, 'reason', 'A reason is required for this trust level.');
    }
    var changedCount = 0;
    for (var start = 0; start < ids.length; start += 400) {
      final chunk = ids.skip(start).take(400).toList(growable: false);
      await database.transaction<void>((transaction) async {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        final rows = await transaction.rawQuery('''
SELECT id, trust_level, revision FROM entities
WHERE id IN ($placeholders) AND is_archived = 0 AND merged_into_entity_id IS NULL
''', chunk);
        final now = _utcNow();
        final refreshIds = <String>[];
        for (final row in rows) {
          final entityId = row['id'] as String;
          final oldLevel = trustLevelFromValue(row['trust_level'] as String?);
          if (oldLevel == level) continue;
          await transaction.update('entities', <String, Object?>{
            'trust_level': trustLevelValue(level),
            'revision': (row['revision'] as int? ?? 1) + 1,
            'updated_at_utc': now,
          }, where: 'id = ? AND merged_into_entity_id IS NULL AND is_archived = 0',
              whereArgs: <Object?>[entityId]);
          await _insertTrustHistory(
            transaction, entityId: entityId, oldLevel: oldLevel, newLevel: level,
            changedAt: now, reason: reason.trim(), note: note.trim(), changedBy: changedBy,
          );
          await _insertEvent(
            transaction,
            entityId: entityId,
            eventType: 'trust_changed',
            title: 'تغيير مستوى الثقة',
            description: '${trustLevelValue(oldLevel)} → ${trustLevelValue(level)}${reason.trim().isEmpty ? '' : '\n${reason.trim()}'}',
            occurredAtUtc: now,
            recordedAtUtc: now,
            source: 'app',
            isVerified: true,
          );
          refreshIds.add(entityId);
          changedCount++;
        }
        if (refreshIds.isNotEmpty) {
          await SearchIndexSynchronizer.refresh(transaction, refreshIds);
        }
      });
    }
    return changedCount;
  }

  /// Adds one previous/alternative name directly from the profile screen.
  Future<void> addAlias(
    String entityId, {
    required ContactAliasType aliasType,
    required String aliasValue,
    String note = '',
  }) async {
    final value = aliasValue.trim();
    if (value.isEmpty) {
      throw ArgumentError.value(
        aliasValue,
        'aliasValue',
        'An alias value is required.',
      );
    }
    final now = _utcNow();
    await database.transaction<void>((transaction) async {
      final exists = await transaction.query(
        'entities',
        columns: <String>['id'],
        where: 'id = ?',
        whereArgs: <Object?>[entityId],
        limit: 1,
      );
      if (exists.isEmpty) {
        throw StateError('Entity $entityId was not found.');
      }
      await transaction.insert('contact_aliases', <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'alias_type': contactAliasTypeValue(aliasType),
        'alias_value': value,
        'recorded_at': now,
        'note': note.trim(),
      });
      await _touchEntity(transaction, entityId, now);
    });
  }

  /// Removes one alias row. Aliases are editable profile data, so unlike the
  /// audit tables this delete is unrestricted.
  Future<void> removeAlias(String aliasId) async {
    await database.transaction<void>((transaction) async {
      final rows = await transaction.query(
        'contact_aliases',
        columns: <String>['entity_id'],
        where: 'id = ?',
        whereArgs: <Object?>[aliasId],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('The alias was not found.');
      }
      final entityId = rows.single['entity_id'] as String;
      await transaction.delete(
        'contact_aliases',
        where: 'id = ?',
        whereArgs: <Object?>[aliasId],
      );
      await _touchEntity(transaction, entityId, _utcNow());
    });
  }

  /// Disables, archives, or reactivates a stored phone number.
  ///
  /// The row and its history are never deleted: `is_active` stays in sync with
  /// `status` so existing owner-lookup and search queries keep working.
  Future<void> setPhoneStatus({
    required String phoneId,
    required PhoneStatus status,
    String? occurredAtUtc,
  }) async {
    final now = _utcNow();
    await database.transaction<void>((transaction) async {
      final rows = await transaction.query(
        'entity_phones',
        columns: <String>['entity_id', 'status'],
        where: 'id = ?',
        whereArgs: <Object?>[phoneId],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('The phone number was not found.');
      }
      final entityId = rows.single['entity_id'] as String;
      final changed = await transaction.update(
        'entity_phones',
        <String, Object?>{
          'status': phoneStatusValue(status),
          'is_active': status == PhoneStatus.active ? 1 : 0,
          'updated_at_utc': now,
        },
        where: 'id = ?',
        whereArgs: <Object?>[phoneId],
      );
      if (changed == 0) {
        throw StateError('The phone number was not found.');
      }
      await _insertEvent(
        transaction,
        entityId: entityId,
        eventType: 'phone_status_changed',
        title: 'تغيير حالة الرقم',
        description: phoneStatusValue(status),
        occurredAtUtc: occurredAtUtc ?? now,
        recordedAtUtc: now,
        source: 'app',
        isVerified: true,
      );
      await _touchEntity(transaction, entityId, now);
      await _refreshSearchIndex(transaction, entityId);
    });
  }

  /// Records one ownership transition of a normalized phone number.
  ///
  /// Rows are append-only: a multi-year chain (2020 → 2023 → 2024) is kept in
  /// full instead of being overwritten by the latest change.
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
  }) async {
    final number = normalizedNumber.trim();
    if (number.isEmpty) {
      throw ArgumentError.value(
        normalizedNumber,
        'normalizedNumber',
        'A normalized phone number is required.',
      );
    }
    if (currentOwnerName.trim().isEmpty && previousOwnerName.trim().isEmpty) {
      throw ArgumentError(
        'At least one owner name is required to record an ownership change.',
      );
    }
    final trimmedChangedAt = changedAt?.trim() ?? '';
    await database.transaction<void>((transaction) async {
      await _insertPhoneIdentityHistory(
        transaction,
        normalizedNumber: number,
        previousEntityId: previousEntityId,
        previousOwnerName: previousOwnerName.trim(),
        currentEntityId: currentEntityId,
        currentOwnerName: currentOwnerName.trim(),
        changedAt: trimmedChangedAt.isEmpty ? _utcNow() : trimmedChangedAt,
        reason: reason.trim(),
        source: source.trim().isEmpty ? 'app' : source.trim(),
        notes: notes.trim(),
      );
    });
  }

  /// Phone identity transitions visible from one contact (as previous or
  /// current owner), newest first.
  Future<List<PhoneIdentityHistoryRecord>> phoneIdentityHistoryFor(
    String entityId,
  ) async {
    final ids = await _historyEntityIds(entityId);
    final placeholders = List<String>.filled(ids.length, '?').join(', ');
    final rows = await database.query(
      'phone_identity_history',
      where: 'current_entity_id IN ($placeholders) OR previous_entity_id IN ($placeholders)',
      whereArgs: <Object?>[...ids, ...ids],
      orderBy: 'changed_at DESC, rowid DESC',
    );
    return rows.map(_phoneIdentityFromRow).toList(growable: false);
  }

  /// Full ownership chain for one normalized number, newest first.
  Future<List<PhoneIdentityHistoryRecord>> phoneIdentityHistoryForNumber(
    String normalizedNumber,
  ) async {
    final rows = await database.query(
      'phone_identity_history',
      where: 'normalized_number = ?',
      whereArgs: <Object?>[normalizedNumber.trim()],
      orderBy: 'changed_at DESC, rowid DESC',
    );
    return rows.map(_phoneIdentityFromRow).toList(growable: false);
  }

  Future<List<String>> _historyEntityIds(String entityId) async {
    final rows = await database.query(
      'entities', columns: <String>['id', 'merged_into_entity_id'],
    );
    final parentById = <String, String>{};
    final childrenByParent = <String, List<String>>{};
    for (final row in rows) {
      final id = row['id'] as String?;
      final parent = row['merged_into_entity_id'] as String?;
      if (id == null) continue;
      if (parent != null && parent.isNotEmpty) {
        parentById[id] = parent;
        childrenByParent.putIfAbsent(parent, () => <String>[]).add(id);
      }
    }
    var root = entityId;
    final rootGuard = <String>{};
    while (parentById.containsKey(root)) {
      if (!rootGuard.add(root)) break;
      final parent = parentById[root]!;
      if (rootGuard.contains(parent)) break;
      root = parent;
    }
    final visited = <String>{root};
    final pending = <String>[root];
    while (pending.isNotEmpty) {
      final parent = pending.removeLast();
      for (final child in childrenByParent[parent] ?? const <String>[]) {
        if (visited.add(child)) pending.add(child);
      }
    }
    return visited.toList(growable: false);
  }

  Future<List<EntityRecord>> _recordsFromRows(List<Map<String, Object?>> rows) async {
    if (rows.isEmpty) return <EntityRecord>[];
    final records = <EntityRecord>[];
    // Stay below SQLite's traditional 999-variable limit, even on older Android.
    for (var start = 0; start < rows.length; start += 400) {
      final end = start + 400 < rows.length ? start + 400 : rows.length;
      final chunk = rows.sublist(start, end);
      final ids = chunk.map((row) => row['id'] as String).toList();
      final placeholders = List<String>.filled(ids.length, '?').join(', ');
      final profiles = await database.query('person_profiles', where: 'entity_id IN ($placeholders)', whereArgs: ids);
      final phones = await database.query('entity_phones', where: 'entity_id IN ($placeholders)', whereArgs: ids, orderBy: 'position ASC, id ASC');
      final tags = await database.rawQuery(
        'SELECT tags.*, entity_tags.entity_id AS _owner_id FROM tags INNER JOIN entity_tags ON entity_tags.tag_id = tags.id WHERE entity_tags.entity_id IN ($placeholders) ORDER BY tags.name COLLATE NOCASE ASC', ids);
      final domains = await database.rawQuery(
        'SELECT life_domains.*, entity_life_domains.entity_id AS _owner_id FROM life_domains INNER JOIN entity_life_domains ON entity_life_domains.life_domain_id = life_domains.id WHERE entity_life_domains.entity_id IN ($placeholders) ORDER BY life_domains.name COLLATE NOCASE ASC', ids);
      final aliases = await database.query('contact_aliases', where: 'entity_id IN ($placeholders)', whereArgs: ids,
        orderBy: "CASE alias_type WHEN 'previous' THEN 0 ELSE 1 END, recorded_at ASC");
      Map<String, List<Map<String, Object?>>> group(List<Map<String, Object?>> values, String key) {
        final result = <String, List<Map<String, Object?>>>{};
        for (final value in values) {
          result.putIfAbsent(value[key] as String, () => <Map<String, Object?>>[]).add(value);
        }
        return result;
      }
      final profileById = group(profiles, 'entity_id');
      final phoneById = group(phones, 'entity_id');
      final tagById = group(tags, '_owner_id');
      final domainById = group(domains, '_owner_id');
      final aliasById = group(aliases, 'entity_id');
      for (final row in chunk) {
        final id = row['id'] as String;
        records.add(_recordFromParts(row,
          profileById[id] ?? const [], phoneById[id] ?? const [],
          tagById[id] ?? const [], domainById[id] ?? const [],
          aliasById[id] ?? const []));
      }
    }
    return records;
  }

  Future<EntityRecord> _recordFromRow(Map<String, Object?> row) async {
    return (await _recordsFromRows(<Map<String, Object?>>[row])).single;
  }

  EntityRecord _recordFromParts(
    Map<String, Object?> row,
    List<Map<String, Object?>> profileRows,
    List<Map<String, Object?>> phoneRows,
    List<Map<String, Object?>> tagRows,
    List<Map<String, Object?>> domainRows,
    List<Map<String, Object?>> aliasRows,
  ) {
    final id = row['id'] as String;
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
      fullName: profile['full_name'] as String? ?? '',
      middleName: profile['middle_name'] as String? ?? '',
      shortName: profile['short_name'] as String? ?? '',
      englishName: profile['english_name'] as String? ?? '',
      avatarPath: profile['avatar_path'] as String? ?? '',
      gender: profile['gender'] as String?,
      birthDate: profile['birth_date'] as String?,
      region: profile['region'] as String? ?? '',
      country: profile['country'] as String? ?? '',
      address: profile['address'] as String? ?? '',
      email: profile['email'] as String? ?? '',
      website: profile['website'] as String? ?? '',
      firstMetAt: profile['first_met_at'] as String?,
      source: profile['source'] as String? ?? '',
      organizationName: profile['organization_name'] as String? ?? '',
      jobTitle: profile['job_title'] as String? ?? '',
      city: profile['city'] as String? ?? '',
      knownSinceUtc: profile['known_since_utc'] as String?,
      metAt: profile['met_at'] as String?,
      phones: phoneRows.map(_phoneFromRow).toList(growable: false),
      aliases: aliasRows.map(_aliasFromRow).toList(growable: false),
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
      'full_name': draft.fullName.trim(),
      'middle_name': draft.middleName.trim(),
      'short_name': draft.shortName.trim(),
      'english_name': draft.englishName.trim(),
      'avatar_path': draft.avatarPath.trim(),
      'gender': draft.gender?.trim(),
      'birth_date': draft.birthDate?.trim(),
      'region': draft.region.trim(),
      'country': draft.country.trim(),
      'address': draft.address.trim(),
      'email': draft.email.trim(),
      'website': draft.website.trim(),
      'first_met_at': draft.firstMetAt?.trim(),
      'source': draft.source.trim(),
      'organization_name': draft.organizationName.trim(),
      'job_title': draft.jobTitle.trim(),
      'city': draft.city.trim(),
      'known_since_utc': draft.knownSinceUtc,
      'met_at': draft.metAt,
    });
  }

  /// Replaces the alias set for one contact. Aliases are profile data (not an
  /// audit trail), so a plain delete + insert inside the caller's transaction
  /// keeps the editor UI simple without weakening any append-only history.
  Future<void> _replaceAliases(
    dynamic executor,
    String entityId,
    List<AliasDraft> aliases,
    String now,
  ) async {
    await executor.delete('contact_aliases', where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
    for (final alias in aliases) {
      final value = alias.aliasValue.trim();
      if (value.isEmpty) {
        continue;
      }
      await executor.insert('contact_aliases', <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'alias_type': contactAliasTypeValue(alias.aliasType),
        'alias_value': value,
        'recorded_at': alias.recordedAt ?? now,
        'note': alias.note.trim(),
      });
    }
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
    // Every stored row is considered so a number the user re-adds matches its
    // existing record (reactivating it) instead of creating a duplicate, and
    // so archived rows are never touched by an unrelated save.
    final existing = (await executor.query(
      'entity_phones',
      where: 'entity_id = ?',
      whereArgs: <Object?>[entityId],
    ) as List).cast<Map<String, Object?>>();
    final normalizedValues = valid
        .map((phone) => normalizePhoneNumber(phone.rawNumber, defaultCountryCode: defaultCountryCode))
        .toSet();
    for (final old in existing) {
      final wasActive = (old['is_active'] as int? ?? 0) == 1;
      if (wasActive && !normalizedValues.contains(old['normalized_e164'])) {
        // Removing a number from the form disables it: the row, its metadata,
        // and its identity history all survive.
        await executor.update(
          'entity_phones',
          <String, Object?>{
            'is_active': 0,
            'status': 'inactive',
            'updated_at_utc': now,
          },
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
      final phoneType = draft.phoneType == PhoneType.unknown
          ? phoneTypeFromLabel(draft.label)
          : draft.phoneType;
      final values = <String, Object?>{
        'label': draft.label.trim().isEmpty ? labelForPhoneType(phoneType) : draft.label.trim(),
        'raw_number': draft.rawNumber.trim(),
        'normalized_e164': normalized,
        'country_code': draft.countryCode.trim(),
        'phone_type': phoneTypeValue(phoneType),
        'carrier': draft.carrier.trim(),
        'is_primary': index == primaryIndex ? 1 : 0,
        'is_preferred': (draft.isPreferred || index == primaryIndex) ? 1 : 0,
        'is_active': 1,
        'status': 'active',
        'position': index,
        'notes': draft.notes.trim(),
        'source': draft.source.trim(),
        'updated_at_utc': now,
      };
      if (matching.isEmpty) {
        await executor.insert('entity_phones', <String, Object?>{
          'id': UuidValue.v4(),
          'entity_id': entityId,
          'created_at_utc': now,
          'added_at': now,
          ...values,
        });
      } else {
        final updateValues = <String, Object?>{...values};
        if (matching.first['added_at'] == null) {
          // Stamp rows written by import paths that predate Sprint 1 so the
          // label-based type backfill can never overwrite a user choice.
          updateValues['added_at'] = now;
        }
        await executor.update(
          'entity_phones',
          updateValues,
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
    final uniqueNames = <String, String>{};
    for (final rawName in names) {
      final name = rawName.trim();
      final normalized = ArabicTextNormalizer.normalizeForComparison(name);
      if (normalized.isNotEmpty) uniqueNames.putIfAbsent(normalized, () => name);
    }
    final rows = (await executor.query('tags') as List).cast<Map<String, Object?>>().toList();
    final occupied = rows.map((row) => row['slug'] as String? ?? '').toSet();
    for (final entry in uniqueNames.entries) {
      final existing = rows.where((row) =>
          ArabicTextNormalizer.normalizeForComparison(row['name'] as String? ?? '') == entry.key).toList();
      String tagId;
      if (existing.isEmpty) {
        tagId = UuidValue.v4();
        final slug = TagSlugger.create(entry.value, occupied);
        await executor.insert('tags', <String, Object?>{
          'id': tagId,
          'name': entry.value,
          'slug': slug,
          'color_hex': '#0D7A6F',
          'icon_key': 'label',
          'is_system': 0,
          'created_at_utc': now,
          'updated_at_utc': now,
        });
        occupied.add(slug);
        rows.add(<String, Object?>{'id': tagId, 'name': entry.value, 'slug': slug});
      } else {
        tagId = existing.first['id'] as String;
      }
      await executor.insert('entity_tags', <String, Object?>{
        'entity_id': entityId,
        'tag_id': tagId,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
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

  Future<void> _insertTrustHistory(
    dynamic executor, {
    required String entityId,
    required TrustLevel? oldLevel,
    required TrustLevel newLevel,
    required String changedAt,
    required String reason,
    String note = '',
    required String changedBy,
  }) async {
    await executor.insert('contact_trust_history', <String, Object?>{
      'id': UuidValue.v4(),
      'entity_id': entityId,
      'old_level': oldLevel == null ? null : trustLevelValue(oldLevel),
      'new_level': trustLevelValue(newLevel),
      'changed_at': changedAt,
      'reason': reason,
      'note': note,
      'changed_by': changedBy,
    });
  }

  Future<void> _insertPhoneIdentityHistory(
    dynamic executor, {
    required String normalizedNumber,
    required String? previousEntityId,
    required String previousOwnerName,
    required String? currentEntityId,
    required String currentOwnerName,
    required String changedAt,
    required String reason,
    required String source,
    required String notes,
  }) async {
    await executor.insert('phone_identity_history', <String, Object?>{
      'id': UuidValue.v4(),
      'normalized_number': normalizedNumber,
      'previous_entity_id': previousEntityId,
      'previous_owner_name': previousOwnerName,
      'current_entity_id': currentEntityId,
      'current_owner_name': currentOwnerName,
      'changed_at': changedAt,
      'reason': reason,
      'source': source,
      'notes': notes,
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
    final phoneType = phoneTypeFromValue(row['phone_type'] as String?);
    final label = row['label'] as String? ?? 'mobile';
    return EntityPhoneRecord(
      id: row['id'] as String,
      entityId: row['entity_id'] as String? ?? '',
      label: label,
      rawNumber: row['raw_number'] as String? ?? '',
      normalizedE164: row['normalized_e164'] as String? ?? '',
      countryCode: row['country_code'] as String? ?? '',
      phoneType: phoneType == PhoneType.unknown
          ? phoneTypeFromLabel(label)
          : phoneType,
      carrier: row['carrier'] as String? ?? '',
      isPrimary: (row['is_primary'] as int? ?? 0) == 1,
      isPreferred: (row['is_preferred'] as int? ?? 0) == 1,
      isActive: (row['is_active'] as int? ?? 0) == 1,
      status: row['status'] == null
          ? ((row['is_active'] as int? ?? 0) == 1
                ? PhoneStatus.active
                : PhoneStatus.inactive)
          : phoneStatusFromValue(row['status'] as String?),
      position: row['position'] as int? ?? 0,
      addedAt: row['added_at'] as String? ?? '',
      lastVerifiedAt: row['last_verified_at'] as String?,
      notes: row['notes'] as String? ?? '',
      source: row['source'] as String? ?? '',
      createdAtUtc: row['created_at_utc'] as String? ?? '',
      updatedAtUtc: row['updated_at_utc'] as String? ?? '',
    );
  }

  ContactAliasRecord _aliasFromRow(Map<String, Object?> row) {
    return ContactAliasRecord(
      id: row['id'] as String,
      entityId: row['entity_id'] as String? ?? '',
      aliasType: contactAliasTypeFromValue(row['alias_type'] as String?),
      aliasValue: row['alias_value'] as String? ?? '',
      recordedAt: row['recorded_at'] as String? ?? '',
      note: row['note'] as String? ?? '',
    );
  }

  TrustHistoryRecord _trustHistoryFromRow(Map<String, Object?> row) {
    final oldLevel = row['old_level'] as String?;
    return TrustHistoryRecord(
      id: row['id'] as String,
      entityId: row['entity_id'] as String? ?? '',
      oldLevel: oldLevel == null || oldLevel.isEmpty
          ? null
          : trustLevelFromValue(oldLevel),
      newLevel: trustLevelFromValue(row['new_level'] as String?),
      changedAt: row['changed_at'] as String? ?? '',
      reason: row['reason'] as String? ?? '',
      note: row['note'] as String? ?? '',
      changedBy: row['changed_by'] as String? ?? 'user',
    );
  }

  PhoneIdentityHistoryRecord _phoneIdentityFromRow(Map<String, Object?> row) {
    return PhoneIdentityHistoryRecord(
      id: row['id'] as String,
      normalizedNumber: row['normalized_number'] as String? ?? '',
      previousEntityId: row['previous_entity_id'] as String?,
      previousOwnerName: row['previous_owner_name'] as String? ?? '',
      currentEntityId: row['current_entity_id'] as String?,
      currentOwnerName: row['current_owner_name'] as String? ?? '',
      changedAt: row['changed_at'] as String? ?? '',
      reason: row['reason'] as String? ?? '',
      source: row['source'] as String? ?? 'app',
      notes: row['notes'] as String? ?? '',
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
      sortOrder: row['sort_order'] as int? ?? 0,
      updatedAtUtc: row['updated_at_utc'] as String?,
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

  String _utcNow() => DateTime.now().toUtc().toIso8601String();
}
