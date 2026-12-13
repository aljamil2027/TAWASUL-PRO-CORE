import 'dart:convert';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../storage/search_index_sync.dart';
import '../text/arabic_text_normalizer.dart';
import 'uuid_value.dart';

class MergeUndoConflict implements Exception {
  final String mergeId;
  final int expectedRevision;
  final int actualRevision;

  const MergeUndoConflict({
    required this.mergeId,
    required this.expectedRevision,
    required this.actualRevision,
  });

  @override
  String toString() => 'تعارض في المراجعة؛ احتُفظ بتعديلات الشخص الباقي. استخدم الاستعادة الجزئية للجهة المدمجة.';
}

class MergeSkippedItem {
  final String type;
  final String id;

  const MergeSkippedItem({required this.type, required this.id});

  Map<String, Object?> toJson() => <String, Object?>{'type': type, 'id': id};
}

class MergeRestoreResult {
  final String mergeId;
  final List<MergeSkippedItem> skipped;

  List<MergeSkippedItem> get skippedItems => skipped;

  const MergeRestoreResult({required this.mergeId, required this.skipped});

  Map<String, Object?> get nonPiiSummary => <String, Object?>{
        'mergeId': mergeId,
        'skippedCount': skipped.length,
        'skipped': skipped.map((item) => item.toJson()).toList(growable: false),
      };
}

/// Append-only-safe contact soft merge. Merge/undo/restore never alter
/// contact_trust_history, phone_identity_history, phone_ownership_history, or
/// timeline_events; only merge metadata in contact_merge_history is updated.
class SoftMergeRepository {
  final Database database;

  const SoftMergeRepository(this.database);

  Future<String> merge({
    required String survivorId,
    required String absorbedId,
  }) async {
    if (survivorId == absorbedId) {
      throw ArgumentError('A contact cannot be merged into itself.');
    }
    final mergeId = UuidValue.v4();
    final now = _now();
    await database.transaction<void>((transaction) async {
      final survivorRows = await transaction.query(
        'entities',
        where: 'id = ? AND merged_into_entity_id IS NULL AND is_archived = 0',
        whereArgs: <Object?>[survivorId],
        limit: 1,
      );
      final absorbedRows = await transaction.query(
        'entities',
        where: 'id = ? AND merged_into_entity_id IS NULL AND is_archived = 0',
        whereArgs: <Object?>[absorbedId],
        limit: 1,
      );
      if (survivorRows.isEmpty || absorbedRows.isEmpty) {
        throw StateError('تعذر الدمج؛ يجب أن يكون الشخصان نشطين وغير مدمجين مسبقاً.');
      }
      final survivor = survivorRows.single;
      final absorbed = absorbedRows.single;
      final survivorPhones = await _rows(transaction, 'entity_phones', 'entity_id = ?', <Object?>[survivorId]);
      final absorbedPhones = await _rows(transaction, 'entity_phones', 'entity_id = ?', <Object?>[absorbedId]);
      final survivorAliases = await _rows(transaction, 'contact_aliases', 'entity_id = ?', <Object?>[survivorId]);
      final absorbedAliases = await _rows(transaction, 'contact_aliases', 'entity_id = ?', <Object?>[absorbedId]);
      final survivorTags = await _rows(transaction, 'entity_tags', 'entity_id = ?', <Object?>[survivorId]);
      final absorbedTags = await _rows(transaction, 'entity_tags', 'entity_id = ?', <Object?>[absorbedId]);
      final survivorProfile = await _firstOrEmpty(transaction, 'person_profiles', 'entity_id = ?', <Object?>[survivorId]);
      final absorbedProfile = await _firstOrEmpty(transaction, 'person_profiles', 'entity_id = ?', <Object?>[absorbedId]);
      final phoneSnapshots = <Map<String, Object?>>[...survivorPhones, ...absorbedPhones];
      final changedPhoneIds = <String>[];
      final survivorActiveNumbers = survivorPhones
          .where((phone) => (phone['is_active'] as int? ?? 0) == 1)
          .map((phone) => phone['normalized_e164'] as String? ?? '')
          .where((number) => number.isNotEmpty)
          .toSet();

      for (final phone in absorbedPhones) {
        final normalized = phone['normalized_e164'] as String? ?? '';
        final phoneId = phone['id'] as String;
        final duplicate = normalized.isNotEmpty && survivorActiveNumbers.contains(normalized);
        if (duplicate) {
          await transaction.rawUpdate(
            "UPDATE entity_phones SET is_active = 0, status = 'archived', notes = CASE WHEN notes = '' THEN ? ELSE notes || char(10) || ? END, updated_at_utc = ?, revision = revision + 1 WHERE id = ?",
            <Object?>['أُرشف الرقم المطابق أثناء دمج جهتي الاتصال.', 'أُرشف الرقم المطابق أثناء دمج جهتي الاتصال.', now, phoneId],
          );
        } else {
          await transaction.update(
            'entity_phones',
            <String, Object?>{
              'entity_id': survivorId,
              'updated_at_utc': now,
              'revision': (phone['revision'] as int? ?? 1) + 1,
            },
            where: 'id = ?',
            whereArgs: <Object?>[phoneId],
          );
          if (normalized.isNotEmpty) survivorActiveNumbers.add(normalized);
        }
        changedPhoneIds.add(phoneId);
      }

      final aliasMergeRecords = <Map<String, Object?>>[];
      for (final alias in absorbedAliases) {
        await transaction.update(
          'contact_aliases',
          <String, Object?>{'entity_id': survivorId},
          where: 'id = ?',
          whereArgs: <Object?>[alias['id']],
        );
        aliasMergeRecords.add(<String, Object?>{
          'id': alias['id'],
          'value': alias['alias_value'],
          'createdByMerge': false,
        });
      }
      final absorbedName = (absorbed['display_name'] as String? ?? '').trim();
      final nameKey = ArabicTextNormalizer.normalizeForComparison(absorbedName);
      final aliasAlreadyPresent = nameKey.isNotEmpty && survivorAliases.any((alias) =>
          ArabicTextNormalizer.normalizeForComparison(alias['alias_value'] as String? ?? '') == nameKey);
      if (nameKey.isNotEmpty && !aliasAlreadyPresent) {
        final aliasId = UuidValue.v4();
        await transaction.insert('contact_aliases', <String, Object?>{
          'id': aliasId,
          'entity_id': survivorId,
          'alias_type': 'previous',
          'alias_value': absorbedName,
          'recorded_at': now,
          'note': 'اسم سابق أضيف أثناء دمج جهتي الاتصال.',
        });
        aliasMergeRecords.add(<String, Object?>{
          'id': aliasId,
          'value': absorbedName,
          'createdByMerge': true,
        });
      }

      final tagMergeRecords = <Map<String, Object?>>[];
      for (final link in absorbedTags) {
        final tagId = link['tag_id'] as String;
        final existed = survivorTags.any((candidate) => candidate['tag_id'] == tagId);
        if (!existed) {
          await transaction.insert('entity_tags', <String, Object?>{
            'entity_id': survivorId,
            'tag_id': tagId,
          });
        }
        final tagRows = await transaction.query(
          'tags',
          columns: <String>['name'],
          where: 'id = ?',
          whereArgs: <Object?>[tagId],
          limit: 1,
        );
        tagMergeRecords.add(<String, Object?>{
          'tagId': tagId,
          'value': tagRows.isEmpty ? '' : tagRows.single['name'],
          'survivorHadTagBefore': existed,
        });
      }

      final survivorNotes = (survivor['notes'] as String? ?? '').trim();
      final absorbedNotes = (absorbed['notes'] as String? ?? '').trim();
      final combinedNotes = <String>[survivorNotes, absorbedNotes]
          .where((value) => value.isNotEmpty)
          .join('\n\n');
      final survivorRevision = (survivor['revision'] as int? ?? 1) + 1;
      final absorbedRevision = (absorbed['revision'] as int? ?? 1) + 1;
      await transaction.update('entities', <String, Object?>{
        'notes': combinedNotes,
        'updated_at_utc': now,
        'revision': survivorRevision,
      }, where: 'id = ?', whereArgs: <Object?>[survivorId]);
      await transaction.update('entities', <String, Object?>{
        'merged_into_entity_id': survivorId,
        'updated_at_utc': now,
        'revision': absorbedRevision,
      }, where: 'id = ?', whereArgs: <Object?>[absorbedId]);

      final postMergePhoneTimes = <Map<String, Object?>>[];
      for (final phoneId in changedPhoneIds) {
        final rows = await transaction.query(
          'entity_phones', columns: <String>['updated_at_utc'],
          where: 'id = ?', whereArgs: <Object?>[phoneId], limit: 1,
        );
        if (rows.isNotEmpty) {
          postMergePhoneTimes.add(<String, Object?>{
            'id': phoneId,
            'updatedAt': rows.single['updated_at_utc'],
          });
        }
      }
      final snapshot = <String, Object?>{
        'survivor': survivor,
        'absorbed': absorbed,
        'survivorProfile': survivorProfile,
        'absorbedProfile': absorbedProfile,
        'phones': phoneSnapshots,
        'survivorAliases': survivorAliases,
        'absorbedAliases': absorbedAliases,
        'survivorTags': survivorTags,
        'absorbedTags': absorbedTags,
        'mergedAliases': aliasMergeRecords,
        'mergedTags': tagMergeRecords,
        'postMergePhoneTimes': postMergePhoneTimes,
      };
      await transaction.insert('contact_merge_history', <String, Object?>{
        'merge_id': mergeId,
        'survivor_entity_id': survivorId,
        'absorbed_entity_id': absorbedId,
        'merged_at_utc': now,
        'survivor_post_merge_revision': survivorRevision,
        'absorbed_post_merge_revision': absorbedRevision,
        'snapshot_json': jsonEncode(snapshot),
      });
      await transaction.insert('timeline_events', <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': survivorId,
        'event_type': 'contact_merged',
        'title': 'دمج جهة اتصال',
        'description': 'تم دمج سجل جهة اتصال بموافقة المستخدم.',
        'occurred_at_utc': now,
        'recorded_at_utc': now,
        'source': 'soft_merge',
        'related_entity_id': absorbedId,
        'is_verified': 1,
      });
      await SearchIndexSynchronizer.refresh(transaction, <String>[survivorId, absorbedId]);
    });
    return mergeId;
  }

  Future<MergeRestoreResult> undoMerge(String mergeId) async {
    final now = _now();
    final skipped = <MergeSkippedItem>[];
    await database.transaction<void>((transaction) async {
      final mergeRows = await transaction.query(
        'contact_merge_history',
        where: 'merge_id = ? AND undone_at_utc IS NULL',
        whereArgs: <Object?>[mergeId],
        limit: 1,
      );
      if (mergeRows.isEmpty) throw StateError('عملية الدمج غير موجودة أو تم التراجع عنها.');
      final merge = mergeRows.single;
      final survivorId = merge['survivor_entity_id'] as String;
      final absorbedId = merge['absorbed_entity_id'] as String;
      final survivor = await _firstOrEmpty(transaction, 'entities', 'id = ?', <Object?>[survivorId]);
      final expected = merge['survivor_post_merge_revision'] as int? ?? -1;
      final actual = survivor['revision'] as int? ?? -1;
      if (actual != expected) {
        throw MergeUndoConflict(mergeId: mergeId, expectedRevision: expected, actualRevision: actual);
      }
      final snapshot = jsonDecode(merge['snapshot_json'] as String) as Map<String, dynamic>;
      skipped.addAll(await _restoreSnapshot(transaction, snapshot, survivorId, absorbedId, now));
      await transaction.update('contact_merge_history', <String, Object?>{
        'undone_at_utc': now,
        'restore_summary_json': jsonEncode(<String, Object?>{
          'mode': 'full', 'skippedCount': skipped.length,
          'skipped': skipped.map((item) => item.toJson()).toList(growable: false),
        }),
      }, where: 'merge_id = ?', whereArgs: <Object?>[mergeId]);
      await _insertMergeEvent(transaction, survivorId, absorbedId, now, 'contact_merge_undone');
      await SearchIndexSynchronizer.refresh(transaction, <String>[survivorId, absorbedId]);
    });
    return MergeRestoreResult(
      mergeId: mergeId,
      skipped: List<MergeSkippedItem>.unmodifiable(skipped),
    );
  }

  /// Conflict-tolerant path: the survivor is not reverted. An absorbed alias or
  /// tag is considered untouched only while its merge-time ID/value is still
  /// present on the survivor. Because aliases/tags have no per-row updated_at,
  /// an edit that changes a value and later reverts it cannot be detected.
  Future<MergeRestoreResult> restoreAbsorbedOnly(String mergeId) async {
    final now = _now();
    final skipped = <MergeSkippedItem>[];
    late String survivorId;
    late String absorbedId;
    await database.transaction<void>((transaction) async {
      final mergeRows = await transaction.query(
        'contact_merge_history',
        where: 'merge_id = ? AND undone_at_utc IS NULL',
        whereArgs: <Object?>[mergeId],
        limit: 1,
      );
      if (mergeRows.isEmpty) throw StateError('عملية الدمج غير موجودة أو تم التراجع عنها.');
      final merge = mergeRows.single;
      survivorId = merge['survivor_entity_id'] as String;
      absorbedId = merge['absorbed_entity_id'] as String;
      final snapshot = jsonDecode(merge['snapshot_json'] as String) as Map<String, dynamic>;
      final phoneSnapshots = _mapList(snapshot['phones']);
      final absorbedPhoneIds = phoneSnapshots
          .where((row) => row['entity_id'] == absorbedId)
          .map((row) => row['id'] as String)
          .toSet();
      final postTimes = _mapList(snapshot['postMergePhoneTimes']);
      var survivorChanged = false;
      final originals = <String, Map<String, Object?>>{
        for (final row in phoneSnapshots) row['id'] as String: row,
      };
      for (final post in postTimes.where((row) => absorbedPhoneIds.contains(row['id']))) {
        final phoneId = post['id'] as String;
        final currentRows = await transaction.query(
          'entity_phones',
          where: 'id = ?', whereArgs: <Object?>[phoneId], limit: 1,
        );
        if (currentRows.isEmpty || currentRows.single['updated_at_utc'] != post['updatedAt']) {
          skipped.add(MergeSkippedItem(type: 'phone', id: phoneId));
          continue;
        }
        if (currentRows.single['entity_id'] == survivorId) survivorChanged = true;
        await _updateRow(transaction, 'entity_phones', originals[phoneId]!);
      }

      for (final record in _mapList(snapshot['mergedAliases'])) {
        final aliasId = record['id'] as String;
        final value = record['value'] as String? ?? '';
        final rows = await transaction.query(
          'contact_aliases', where: 'id = ? AND entity_id = ?',
          whereArgs: <Object?>[aliasId, survivorId], limit: 1,
        );
        if (rows.isEmpty || rows.single['alias_value'] != value) {
          skipped.add(MergeSkippedItem(type: 'alias', id: aliasId));
          continue;
        }
        survivorChanged = true;
        if (record['createdByMerge'] == true) {
          await transaction.delete('contact_aliases', where: 'id = ?', whereArgs: <Object?>[aliasId]);
        } else {
          await transaction.update('contact_aliases', <String, Object?>{'entity_id': absorbedId},
              where: 'id = ?', whereArgs: <Object?>[aliasId]);
        }
      }

      for (final record in _mapList(snapshot['mergedTags'])) {
        if (record['survivorHadTagBefore'] == true) continue;
        final tagId = record['tagId'] as String;
        final tag = await transaction.query('tags', columns: <String>['id'],
            where: 'id = ?', whereArgs: <Object?>[tagId], limit: 1);
        final survivorLink = await transaction.query('entity_tags',
            where: 'entity_id = ? AND tag_id = ?', whereArgs: <Object?>[survivorId, tagId], limit: 1);
        if (tag.isEmpty || survivorLink.isEmpty) {
          skipped.add(MergeSkippedItem(type: 'tag', id: tagId));
          continue;
        }
        await transaction.delete('entity_tags',
            where: 'entity_id = ? AND tag_id = ?', whereArgs: <Object?>[survivorId, tagId]);
        survivorChanged = true;
        await transaction.insert('entity_tags', <String, Object?>{'entity_id': absorbedId, 'tag_id': tagId},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }

      await transaction.update('entities', <String, Object?>{
        'merged_into_entity_id': null,
        'revision': (await _revision(transaction, absorbedId)) + 1,
        'updated_at_utc': now,
      }, where: 'id = ?', whereArgs: <Object?>[absorbedId]);
      if (survivorChanged) {
        await transaction.rawUpdate(
          'UPDATE entities SET revision = revision + 1, updated_at_utc = ? WHERE id = ?',
          <Object?>[now, survivorId],
        );
      }
      await transaction.update('contact_merge_history', <String, Object?>{
        'undone_at_utc': now,
        'restore_summary_json': jsonEncode(<String, Object?>{
          'mode': 'absorbed_only',
          'skippedCount': skipped.length,
          'skipped': skipped.map((item) => item.toJson()).toList(growable: false),
        }),
      }, where: 'merge_id = ?', whereArgs: <Object?>[mergeId]);
      await _insertMergeEvent(transaction, survivorId, absorbedId, now, 'contact_merge_absorbed_restored');
      await SearchIndexSynchronizer.refresh(transaction, <String>[survivorId, absorbedId]);
    });
    return MergeRestoreResult(
      mergeId: mergeId,
      skipped: List<MergeSkippedItem>.unmodifiable(skipped),
    );
  }

  Future<List<String>> historyEntityIds(String survivorId) async {
    final rows = await database.query(
      'entities',
      columns: <String>['id', 'merged_into_entity_id'],
    );
    final childrenByParent = <String, List<String>>{};
    for (final row in rows) {
      final id = row['id'] as String?;
      final parent = row['merged_into_entity_id'] as String?;
      if (id != null && parent != null && parent.isNotEmpty) {
        childrenByParent.putIfAbsent(parent, () => <String>[]).add(id);
      }
    }
    final visited = <String>{survivorId};
    final pending = <String>[survivorId];
    while (pending.isNotEmpty) {
      final parent = pending.removeLast();
      for (final child in childrenByParent[parent] ?? const <String>[]) {
        if (visited.add(child)) pending.add(child);
      }
    }
    return visited.toList(growable: false);
  }

  Future<List<MergeSkippedItem>> _restoreSnapshot(
    dynamic transaction,
    Map<String, dynamic> snapshot,
    String survivorId,
    String absorbedId,
    String now,
  ) async {
    final skipped = <MergeSkippedItem>[];
    for (final phone in _mapList(snapshot['phones'])) {
      await _updateRow(transaction, 'entity_phones', phone);
    }
    await transaction.delete('contact_aliases',
        where: 'entity_id IN (?, ?)', whereArgs: <Object?>[survivorId, absorbedId]);
    for (final alias in <Map<String, Object?>>[
      ..._mapList(snapshot['survivorAliases']),
      ..._mapList(snapshot['absorbedAliases']),
    ]) {
      await transaction.insert('contact_aliases', alias, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await transaction.delete('entity_tags',
        where: 'entity_id IN (?, ?)', whereArgs: <Object?>[survivorId, absorbedId]);
    final restoredLinks = <String>{};
    for (final tag in <Map<String, Object?>>[
      ..._mapList(snapshot['survivorTags']),
      ..._mapList(snapshot['absorbedTags']),
    ]) {
      final tagId = tag['tag_id'] as String? ?? '';
      if (tagId.isEmpty || !restoredLinks.add('${tag['entity_id']}:$tagId')) continue;
      final exists = (await transaction.query('tags', columns: <String>['id'],
          where: 'id = ?', whereArgs: <Object?>[tagId], limit: 1) as List)
          .cast<Map<String, Object?>>();
      if (exists.isEmpty) {
        skipped.add(MergeSkippedItem(type: 'tag', id: tagId));
        continue;
      }
      await transaction.insert('entity_tags', tag, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    final survivorSnapshot = Map<String, Object?>.from(snapshot['survivor'] as Map);
    final absorbedSnapshot = Map<String, Object?>.from(snapshot['absorbed'] as Map);
    survivorSnapshot['revision'] = (await _revision(transaction, survivorId)) + 1;
    survivorSnapshot['updated_at_utc'] = now;
    absorbedSnapshot['merged_into_entity_id'] = null;
    absorbedSnapshot['revision'] = (await _revision(transaction, absorbedId)) + 1;
    absorbedSnapshot['updated_at_utc'] = now;
    await _updateRow(transaction, 'entities', survivorSnapshot);
    await _updateRow(transaction, 'entities', absorbedSnapshot);
    return skipped;
  }

  Future<void> _insertMergeEvent(
    dynamic transaction,
    String survivorId,
    String absorbedId,
    String now,
    String eventType,
  ) async {
    await transaction.insert('timeline_events', <String, Object?>{
      'id': UuidValue.v4(),
      'entity_id': survivorId,
      'event_type': eventType,
      'title': 'تحديث حالة دمج جهتي اتصال',
      'description': 'تم تنفيذ إجراء استعادة بموافقة المستخدم.',
      'occurred_at_utc': now,
      'recorded_at_utc': now,
      'source': 'soft_merge',
      'related_entity_id': absorbedId,
      'is_verified': 1,
    });
  }

  static Future<List<Map<String, Object?>>> _rows(
    dynamic executor,
    String table,
    String where,
    List<Object?> args,
  ) async => (await executor.query(table, where: where, whereArgs: args) as List)
      .cast<Map<String, Object?>>();

  static Future<Map<String, Object?>> _firstOrEmpty(
    dynamic executor,
    String table,
    String where,
    List<Object?> args,
  ) async {
    final rows = await _rows(executor, table, where, args);
    return rows.isEmpty ? <String, Object?>{} : rows.single;
  }

  static List<Map<String, Object?>> _mapList(Object? value) {
    if (value is! List) return <Map<String, Object?>>[];
    return value.map((row) => Map<String, Object?>.from(row as Map)).toList(growable: false);
  }

  static Future<void> _updateRow(dynamic executor, String table, Map<String, Object?> row) async {
    final values = Map<String, Object?>.from(row);
    const idColumn = 'id';
    final id = values.remove(idColumn);
    if (id == null || values.isEmpty) return;
    await executor.update(table, values, where: '$idColumn = ?', whereArgs: <Object?>[id]);
  }

  static Future<int> _revision(dynamic executor, String entityId) async {
    final rows = (await executor.query(
      'entities',
      columns: <String>['revision'],
      where: 'id = ?',
      whereArgs: <Object?>[entityId],
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    return rows.isEmpty ? 0 : (rows.single['revision'] as int? ?? 0);
  }

  static String _now() => DateTime.now().toUtc().toIso8601String();
}
