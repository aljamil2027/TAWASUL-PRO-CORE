import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/tag_slugger.dart';
import '../../../core/identity/uuid_value.dart';
import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/storage/database_schema.dart';
import '../../../core/storage/search_index_sync.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../../import/data/import_repository.dart';
import '../domain/classification_models.dart';

abstract class ClassificationRepository {
  Future<List<WorkshopContact>> list(WorkshopFilter filter);

  Future<Map<String, int>> categoryCounts();

  Future<List<String>> matchingEntityIds(WorkshopFilter filter);

  Stream<List<String>> matchingEntityIdChunks(WorkshopFilter filter, {int chunkSize = 400});

  Future<int> countMatching(WorkshopFilter filter);

  Future<int> applyBatchToFilter({
    required WorkshopFilter filter,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
    String source = 'bulk',
  });

  Future<int> archiveMatchingFilter(WorkshopFilter filter);

  Future<int> archiveEntityIds(Iterable<String> entityIds);

  Future<List<Map<String, Object?>>> recentClassificationHistory({int limit = 100});

  Future<String> createCategory(String name);

  Future<void> renameCategory(String categoryId, String name);

  Future<int> deleteCategory(String categoryId);

  Future<List<Map<String, Object?>>> classificationHistoryFor(String entityId);

  Future<ClassificationBatchResult> applyBatch({
    required List<String> entityIds,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
    String source = 'bulk',
  });
}

/// Bulk categorization over the encrypted identity tables. Every 500-row
/// chunk commits tag links, entity revisions, and the FTS5/search-index
/// refresh in one SQLCipher transaction.
class SqlcipherClassificationRepository implements ClassificationRepository {
  final Database database;
  final String defaultCountryCode;

  const SqlcipherClassificationRepository(
    this.database, {
    this.defaultCountryCode = '+967',
  });

  static const categoryCountsSql = '''
SELECT COALESCE(t.id, '__uncategorized__') AS category_key,
       COALESCE(t.name, 'غير مصنف') AS category_name,
       COUNT(DISTINCT e.id) AS contact_count
FROM entities e
LEFT JOIN entity_tags et ON et.entity_id = e.id
LEFT JOIN tags t ON t.id = et.tag_id
WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
GROUP BY COALESCE(t.id, '__uncategorized__'), COALESCE(t.name, 'غير مصنف')
''';

  // Only integer rowids returned by SQLite enter the predicate; the prefix
  // itself remains bound. List, count and bulk mutation use the same verdict.
  Future<String> _prefixPredicate(String prefix) async {
    final phones = await database.rawQuery('''
SELECT p.rowid AS rid, p.raw_number, p.normalized_e164
FROM entity_phones p JOIN entities e ON e.id = p.entity_id
WHERE p.is_active = 1 AND e.merged_into_entity_id IS NULL AND e.is_archived = 0
AND substr(p.normalized_e164, 1, length(?)) = ?
''', [prefix, prefix]);
    final engine = PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode);
    final ids = phones.where((p) => engine.classify(p['raw_number'] as String).plausible &&
        engine.classify(p['normalized_e164'] as String).plausible).map((p) => p['rid'] as int);
    if (ids.isEmpty) return '0';
    return 'e.id IN (SELECT entity_id FROM entity_phones WHERE rowid IN (${ids.join(',')}))';
  }

  @override
  Future<List<WorkshopContact>> list(WorkshopFilter filter) async {
    final where = <String>['e.is_archived = 0', 'e.merged_into_entity_id IS NULL'];
    final args = <Object?>[];
    switch (filter.scope) {
      case WorkshopScope.all:
        break;
      case WorkshopScope.uncategorized:
        where.add('NOT EXISTS (SELECT 1 FROM entity_tags et WHERE et.entity_id = e.id)');
      case WorkshopScope.importBatch:
        if (filter.batchId.isNotEmpty) {
          where.add(
            'EXISTS (SELECT 1 FROM import_job_items ji WHERE ji.entity_id = e.id AND ji.job_id = ?)',
          );
          args.add(filter.batchId);
        }
      case WorkshopScope.operatorPrefix:
        if (filter.prefix.isNotEmpty) where.add(await _prefixPredicate(filter.prefix));
      case WorkshopScope.ftsSearch:
        final normalized = ArabicTextNormalizer.normalize(filter.query).trim();
        if (normalized.isNotEmpty) {
          if (await DatabaseSchema.hasFts5(database)) {
            final tokens = normalized
                .split(' ')
                .where((token) => token.isNotEmpty)
                .map((token) => '"${token.replaceAll('"', '""')}"')
                .join(' AND ');
            where.add(
              'e.id IN (SELECT entity_id FROM entities_fts WHERE entities_fts MATCH ?)',
            );
            args.add(tokens);
          } else if (await _hasTable(database, 'entities_search_index')) {
            where.add(
              'e.id IN (SELECT entity_id FROM entities_search_index WHERE search_text LIKE ?)',
            );
            args.add('%$normalized%');
          } else {
            where.add('0 = 1');
          }
        }
      case WorkshopScope.category:
        if (filter.categoryId.isNotEmpty) {
          where.add('EXISTS (SELECT 1 FROM entity_tags cat_et WHERE cat_et.entity_id = e.id AND cat_et.tag_id = ?)');
          args.add(filter.categoryId);
        }
      case WorkshopScope.trustTier:
        if (filter.trustValue.isNotEmpty) {
          where.add('e.trust_level = ?');
          args.add(filter.trustValue);
        }
    }

    final rows = await database.rawQuery(
      '''
SELECT
  e.id AS id,
  e.display_name AS display_name,
  COALESCE((
    SELECT ep.raw_number FROM entity_phones ep
    WHERE ep.entity_id = e.id AND ep.is_active = 1
    ORDER BY ep.is_primary DESC, ep.position ASC LIMIT 1
  ), '') AS raw_number,
  COALESCE((
    SELECT ep.normalized_e164 FROM entity_phones ep
    WHERE ep.entity_id = e.id AND ep.is_active = 1
    ORDER BY ep.is_primary DESC, ep.position ASC LIMIT 1
  ), '') AS normalized_e164,
  COALESCE((
    SELECT group_concat(t.name, ' | ')
    FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id
    WHERE et.entity_id = e.id
  ), '') AS tag_names,
  COALESCE((
    SELECT ji.job_id FROM import_job_items ji
    WHERE ji.entity_id = e.id
    ORDER BY ji.created_at_utc DESC, ji.id DESC LIMIT 1
  ), '') AS import_batch_id
FROM entities e
WHERE ${where.join(' AND ')}
ORDER BY e.display_name COLLATE NOCASE ASC
''',
      args,
    );
    return rows.map(WorkshopContact.fromRow).toList(growable: false);
  }

  @override
  Future<Map<String, int>> categoryCounts() async {
    final rows = await database.rawQuery(categoryCountsSql);
    return <String, int>{
      for (final row in rows)
        row['category_name'] as String: row['contact_count'] as int? ?? 0,
    };
  }

  Future<List<Object?>> _filterWhere(WorkshopFilter filter, List<String> where) async {
    final args = <Object?>[];
    switch (filter.scope) {
      case WorkshopScope.all:
      case WorkshopScope.uncategorized:
        if (filter.scope == WorkshopScope.uncategorized) {
          where.add('NOT EXISTS (SELECT 1 FROM entity_tags et WHERE et.entity_id = e.id)');
        }
      case WorkshopScope.importBatch:
        if (filter.batchId.isNotEmpty) {
          where.add('EXISTS (SELECT 1 FROM import_job_items ji WHERE ji.entity_id = e.id AND ji.job_id = ?)');
          args.add(filter.batchId);
        }
      case WorkshopScope.operatorPrefix:
        if (filter.prefix.isNotEmpty) where.add(await _prefixPredicate(filter.prefix));
      case WorkshopScope.ftsSearch:
        final normalized = ArabicTextNormalizer.normalize(filter.query).trim();
        if (normalized.isNotEmpty) {
          if (await DatabaseSchema.hasFts5(database)) {
            where.add('e.id IN (SELECT entity_id FROM entities_fts WHERE entities_fts MATCH ?)');
            final tokens = normalized
                .split(' ')
                .where((token) => token.isNotEmpty)
                .map((token) => '"${token.replaceAll('"', '""')}"')
                .join(' AND ');
            args.add(tokens);
          } else {
            where.add('e.id IN (SELECT entity_id FROM entities_search_index WHERE search_text LIKE ?)');
            args.add('%$normalized%');
          }
        }
      case WorkshopScope.category:
        if (filter.categoryId.isNotEmpty) {
          where.add('EXISTS (SELECT 1 FROM entity_tags cat_et WHERE cat_et.entity_id = e.id AND cat_et.tag_id = ?)');
          args.add(filter.categoryId);
        }
      case WorkshopScope.trustTier:
        if (filter.trustValue.isNotEmpty) {
          where.add('e.trust_level = ?');
          args.add(filter.trustValue);
        }
    }
    return args;
  }

  @override
  Future<List<String>> matchingEntityIds(WorkshopFilter filter) async {
    final where = <String>['e.is_archived = 0', 'e.merged_into_entity_id IS NULL'];
    final args = await _filterWhere(filter, where);
    final rows = await database.rawQuery(
      'SELECT e.id FROM entities e WHERE ${where.join(' AND ')} ORDER BY e.id', args,
    );
    return rows.map((row) => row['id'] as String).toList(growable: false);
  }

  @override
  Stream<List<String>> matchingEntityIdChunks(WorkshopFilter filter, {int chunkSize = 400}) async* {
    if (chunkSize < 1 || chunkSize > 900) throw ArgumentError.value(chunkSize, 'chunkSize');
    String cursor = '';
    while (true) {
      final where = <String>['e.is_archived = 0', 'e.merged_into_entity_id IS NULL'];
      final args = await _filterWhere(filter, where);
      where.add('e.id > ?');
      args.add(cursor);
      final rows = await database.rawQuery(
        'SELECT e.id FROM entities e WHERE ${where.join(' AND ')} ORDER BY e.id LIMIT $chunkSize',
        args,
      );
      if (rows.isEmpty) return;
      final ids = rows.map((row) => row['id'] as String).toList(growable: false);
      cursor = ids.last;
      yield ids;
      if (ids.length < chunkSize) return;
    }
  }

  @override
  Future<int> countMatching(WorkshopFilter filter) async {
    final where = <String>['e.is_archived = 0', 'e.merged_into_entity_id IS NULL'];
    final args = await _filterWhere(filter, where);
    final rows = await database.rawQuery(
      'SELECT COUNT(*) AS n FROM entities e WHERE ${where.join(' AND ')}', args,
    );
    return rows.first['n'] as int? ?? 0;
  }

  @override
  Future<int> applyBatchToFilter({
    required WorkshopFilter filter,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
    String source = 'bulk',
  }) async {
    var changed = 0;
    String cursor = '';
    while (true) {
      final where = <String>['e.is_archived = 0', 'e.merged_into_entity_id IS NULL'];
      final args = await _filterWhere(filter, where);
      where.add('e.id > ?');
      args.add(cursor);
      final rows = await database.rawQuery(
        'SELECT e.id FROM entities e WHERE ${where.join(' AND ')} ORDER BY e.id LIMIT 400',
        args,
      );
      if (rows.isEmpty) break;
      final ids = rows.map((row) => row['id'] as String).toList(growable: false);
      cursor = ids.last;
      final result = await applyBatch(
        entityIds: ids, action: action, tagName: tagName, fromTagName: fromTagName, source: source,
      );
      changed += result.affectedCount;
      if (ids.length < 400) break;
    }
    return changed;
  }

  @override
  Future<int> archiveMatchingFilter(WorkshopFilter filter) async {
    var archived = 0;
    String cursor = '';
    while (true) {
      final where = <String>['e.is_archived = 0', 'e.merged_into_entity_id IS NULL'];
      final args = await _filterWhere(filter, where);
      where.add('e.id > ?');
      args.add(cursor);
      final rows = await database.rawQuery(
        'SELECT e.id FROM entities e WHERE ${where.join(' AND ')} ORDER BY e.id LIMIT 400', args,
      );
      if (rows.isEmpty) break;
      final ids = rows.map((row) => row['id'] as String).toList(growable: false);
      cursor = ids.last;
      archived += await archiveEntityIds(ids);
      if (ids.length < 400) break;
    }
    return archived;
  }

  @override
  Future<int> archiveEntityIds(Iterable<String> entityIds) async {
    var archived = 0;
    for (final chunk in ImportSqlLimits.chunkValues(entityIds.toSet().toList(growable: false))) {
      await database.transaction<void>((transaction) async {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        final now = DateTime.now().toUtc().toIso8601String();
        archived += await transaction.rawUpdate(
          'UPDATE entities SET is_archived = 1, revision = revision + 1, updated_at_utc = ? '
          'WHERE id IN ($placeholders) AND is_archived = 0 AND merged_into_entity_id IS NULL',
          <Object?>[now, ...chunk],
        );
        await SearchIndexSynchronizer.refresh(transaction, chunk);
      });
    }
    return archived;
  }

  @override
  Future<List<Map<String, Object?>>> recentClassificationHistory({int limit = 100}) =>
      database.rawQuery('''
SELECT h.* FROM classification_history h
INNER JOIN entities e ON e.id = h.entity_id
WHERE e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY h.changed_at_utc DESC LIMIT ?
''', <Object?>[limit]);

  @override
  Future<ClassificationBatchResult> applyBatch({
    required List<String> entityIds,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
    String source = 'bulk',
  }) async {
    final uniqueIds = entityIds.toSet().toList(growable: false);
    final resolvedTagName = tagName?.trim() ?? '';
    if (uniqueIds.isEmpty) {
      return ClassificationBatchResult(
        action: action,
        tagName: resolvedTagName,
        affectedCount: 0,
      );
    }
    if (action != ClassificationAction.clear && resolvedTagName.isEmpty) {
      throw ArgumentError('A category name is required for assign and move.');
    }

    var affectedTotal = 0;
    for (final chunk in ImportSqlLimits.chunkValues(uniqueIds)) {
      await database.transaction<void>((transaction) async {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        final activeRows = await transaction.query(
          'entities', columns: <String>['id'],
          where: 'id IN ($placeholders) AND is_archived = 0 AND merged_into_entity_id IS NULL',
          whereArgs: chunk,
        );
        final activeIds = activeRows.map((row) => row['id'] as String).toList(growable: false);
        if (activeIds.isEmpty) return;
        affectedTotal += activeIds.length;
        final activePlaceholders = List<String>.filled(activeIds.length, '?').join(', ');
        final existingLinks = await transaction.rawQuery('''
SELECT et.entity_id, et.tag_id, t.name
FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id
WHERE et.entity_id IN ($activePlaceholders)
''', activeIds);
        final batch = transaction.batch();
        String? resolvedTagId;
        if (action == ClassificationAction.clear) {
          batch.delete(
            'entity_tags',
            where: 'entity_id IN ($activePlaceholders)',
            whereArgs: activeIds,
          );
        } else if (action == ClassificationAction.remove) {
          final sourceTagId = await _findTagId(transaction, resolvedTagName);
          if (sourceTagId != null) {
            batch.delete(
              'entity_tags',
              where: 'entity_id IN ($activePlaceholders) AND tag_id = ?',
              whereArgs: <Object?>[...activeIds, sourceTagId],
            );
          }
        } else {
          final tagId = await _resolveTagId(transaction, resolvedTagName);
          resolvedTagId = tagId;
          if (action == ClassificationAction.move) {
            final sourceName = fromTagName?.trim() ?? '';
            if (sourceName.isNotEmpty) {
              final sourceTagId = await _findTagId(transaction, sourceName);
              if (sourceTagId != null) {
                batch.delete(
                  'entity_tags',
                  where: 'entity_id IN ($activePlaceholders) AND tag_id = ?',
                  whereArgs: <Object?>[...activeIds, sourceTagId],
                );
              }
            }
          }
          for (final id in activeIds) {
            batch.rawInsert(
              'INSERT OR IGNORE INTO entity_tags (entity_id, tag_id) VALUES (?, ?)',
              <Object?>[id, tagId],
            );
          }
        }
        batch.rawUpdate(
          'UPDATE entities SET updated_at_utc = ?, revision = revision + 1 '
          'WHERE id IN ($activePlaceholders) AND is_archived = 0 AND merged_into_entity_id IS NULL',
          <Object?>[DateTime.now().toUtc().toIso8601String(), ...activeIds],
        );
        await batch.commit(noResult: true);
        final now = DateTime.now().toUtc().toIso8601String();
        for (final link in existingLinks) {
          final wasAffected = action == ClassificationAction.clear ||
              action == ClassificationAction.remove &&
                  ArabicTextNormalizer.normalizeForComparison(link['name'] as String? ?? '') ==
                      ArabicTextNormalizer.normalizeForComparison(resolvedTagName) ||
              action == ClassificationAction.move &&
                  fromTagName != null && fromTagName.trim().isNotEmpty &&
                  ArabicTextNormalizer.normalizeForComparison(link['name'] as String? ?? '') ==
                      ArabicTextNormalizer.normalizeForComparison(fromTagName);
          if (wasAffected) {
            await _appendClassificationHistory(
              transaction, entityId: link['entity_id'] as String,
              categoryId: link['tag_id'] as String,
              categoryName: link['name'] as String? ?? '',
              action: action == ClassificationAction.move ? 'moved_out' : 'removed',
              source: source, changedAt: now,
            );
          }
        }
        if ((action == ClassificationAction.assign || action == ClassificationAction.move) &&
            resolvedTagId != null) {
          final destination = (await transaction.query('tags', columns: <String>['id', 'name'],
            where: 'id = ?', whereArgs: <Object?>[resolvedTagId], limit: 1)).single;
          for (final id in activeIds) {
            await _appendClassificationHistory(
              transaction, entityId: id, categoryId: destination['id'] as String,
              categoryName: destination['name'] as String? ?? resolvedTagName,
              action: action == ClassificationAction.move ? 'moved_in' : 'assigned',
              source: source, changedAt: now,
            );
          }
        }
        await SearchIndexSynchronizer.refresh(transaction, activeIds);
      });
    }
    return ClassificationBatchResult(
      action: action,
      tagName: resolvedTagName,
      affectedCount: affectedTotal,
    );
  }

  @override
  Future<String> createCategory(String name) async {
    final value = name.trim();
    final normalized = ArabicTextNormalizer.normalizeForComparison(value);
    if (normalized.isEmpty) throw ArgumentError('A category name is required.');
    final id = UuidValue.v4();
    await database.transaction<void>((transaction) async {
      final existing = (await transaction.query('tags') as List).cast<Map<String, Object?>>();
      if (existing.any((row) => ArabicTextNormalizer.normalizeForComparison(row['name'] as String? ?? '') == normalized)) {
        throw StateError('يوجد تصنيف بالاسم نفسه.');
      }
      final maxOrderRows = await transaction.rawQuery('SELECT COALESCE(MAX(sort_order), -1) AS n FROM tags');
      final sortOrder = (maxOrderRows.single['n'] as int? ?? -1) + 1;
      await transaction.insert('tags', <String, Object?>{
        'id': id,
        'name': value,
        'slug': TagSlugger.create(value, existing.map((row) => row['slug'] as String? ?? '').toSet()),
        'color_hex': '#0D7A6F',
        'icon_key': 'label',
        'is_system': 0,
        'created_at_utc': DateTime.now().toUtc().toIso8601String(),
        'sort_order': sortOrder,
        'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
      });
    });
    return id;
  }

  @override
  Future<void> renameCategory(String categoryId, String name) async {
    final value = name.trim();
    final normalized = ArabicTextNormalizer.normalizeForComparison(value);
    if (normalized.isEmpty) throw ArgumentError('A category name is required.');
    await database.transaction<void>((transaction) async {
      final rows = (await transaction.query('tags') as List).cast<Map<String, Object?>>();
      if (!rows.any((row) => row['id'] == categoryId)) throw StateError('التصنيف غير موجود.');
      if (rows.any((row) => row['id'] != categoryId &&
          ArabicTextNormalizer.normalizeForComparison(row['name'] as String? ?? '') == normalized)) {
        throw StateError('يوجد تصنيف بالاسم نفسه.');
      }
      await transaction.update('tags', <String, Object?>{
        'name': value,
        'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
      }, where: 'id = ?', whereArgs: <Object?>[categoryId]);
      final links = await transaction.rawQuery('''
SELECT DISTINCT e.id FROM entities e INNER JOIN entity_tags et ON et.entity_id = e.id
WHERE et.tag_id = ? AND e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY e.id
''', <Object?>[categoryId]);
      final ids = links.map((row) => row['id'] as String).toList(growable: false);
      for (final chunk in ImportSqlLimits.chunkValues(ids)) {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        final now = DateTime.now().toUtc().toIso8601String();
        await transaction.rawUpdate(
          'UPDATE entities SET revision = revision + 1, updated_at_utc = ? WHERE id IN ($placeholders)',
          <Object?>[now, ...chunk],
        );
        await SearchIndexSynchronizer.refresh(transaction, chunk);
      }
    });
  }

  @override
  Future<int> deleteCategory(String categoryId) async {
    var contactsChanged = 0;
    await database.transaction<void>((transaction) async {
      final categories = await transaction.query('tags', where: 'id = ?', whereArgs: <Object?>[categoryId], limit: 1);
      if (categories.isEmpty) return;
      final categoryName = categories.single['name'] as String? ?? '';
      final rows = await transaction.rawQuery('''
SELECT DISTINCT e.id, e.is_archived, e.merged_into_entity_id
FROM entities e INNER JOIN entity_tags et ON et.entity_id = e.id
WHERE et.tag_id = ? ORDER BY e.id
''', <Object?>[categoryId]);
      final activeIds = rows
          .where((row) => (row['is_archived'] as int? ?? 0) == 0 && row['merged_into_entity_id'] == null)
          .map((row) => row['id'] as String)
          .toList(growable: false);
      final now = DateTime.now().toUtc().toIso8601String();
      for (final row in rows.where((row) =>
          (row['is_archived'] as int? ?? 0) == 0 && row['merged_into_entity_id'] == null)) {
        await _appendClassificationHistory(
          transaction,
          entityId: row['id'] as String,
          categoryId: categoryId,
          categoryName: categoryName,
          action: 'category_deleted',
          source: 'system',
          changedAt: now,
        );
      }
      for (final chunk in ImportSqlLimits.chunkValues(activeIds)) {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        await transaction.rawUpdate(
          'UPDATE entities SET revision = revision + 1, updated_at_utc = ? WHERE id IN ($placeholders)',
          <Object?>[now, ...chunk],
        );
        await SearchIndexSynchronizer.refresh(transaction, chunk);
        contactsChanged += chunk.length;
      }
      if (await _hasTable(transaction, 'classification_rules')) {
        await transaction.update('classification_rules', <String, Object?>{'is_enabled': 0, 'updated_at_utc': now},
            where: 'target_category_id = ?', whereArgs: <Object?>[categoryId]);
      }
      await transaction.delete('tags', where: 'id = ?', whereArgs: <Object?>[categoryId]);
    });
    return contactsChanged;
  }

  @override
  Future<List<Map<String, Object?>>> classificationHistoryFor(String entityId) async {
    final entities = await database.query('entities', columns: <String>['id', 'merged_into_entity_id']);
    final parentById = <String, String>{};
    final children = <String, List<String>>{};
    for (final entity in entities) {
      final id = entity['id'] as String?;
      final parent = entity['merged_into_entity_id'] as String?;
      if (id != null && parent != null) {
        parentById[id] = parent;
        children.putIfAbsent(parent, () => <String>[]).add(id);
      }
    }
    var root = entityId;
    final guard = <String>{};
    while (parentById.containsKey(root) && guard.add(root)) {
      final parent = parentById[root]!;
      if (guard.contains(parent)) break;
      root = parent;
    }
    final ids = <String>{root};
    final pending = <String>[root];
    while (pending.isNotEmpty) {
      final current = pending.removeLast();
      for (final child in children[current] ?? const <String>[]) {
        if (ids.add(child)) pending.add(child);
      }
    }
    final output = <Map<String, Object?>>[];
    for (final chunk in ImportSqlLimits.chunkValues(ids.toList(growable: false))) {
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');
      output.addAll(await database.rawQuery(
        'SELECT * FROM classification_history WHERE entity_id IN ($placeholders) ORDER BY changed_at_utc DESC',
        chunk,
      ));
    }
    output.sort((a, b) => (b['changed_at_utc'] as String? ?? '').compareTo(a['changed_at_utc'] as String? ?? ''));
    return output;
  }

  Future<String?> _findTagId(dynamic executor, String name) async {
    final normalized = ArabicTextNormalizer.normalizeForComparison(name);
    if (normalized.isEmpty) return null;
    final rows = (await executor.query('tags', columns: <String>['id', 'name']) as List)
        .cast<Map<String, Object?>>();
    for (final row in rows) {
      if (ArabicTextNormalizer.normalizeForComparison(row['name'] as String? ?? '') == normalized) {
        return row['id'] as String;
      }
    }
    return null;
  }

  Future<String> _resolveTagId(dynamic executor, String name) async {
    final normalized = ArabicTextNormalizer.normalizeForComparison(name);
    if (normalized.isEmpty) throw ArgumentError('A category name is required.');
    final rows = (await executor.query('tags') as List).cast<Map<String, Object?>>();
    for (final row in rows) {
      if (ArabicTextNormalizer.normalizeForComparison(row['name'] as String? ?? '') == normalized) {
        return row['id'] as String;
      }
    }
    final occupied = rows.map((row) => row['slug'] as String? ?? '').toSet();
    final id = UuidValue.v4();
    await executor.insert('tags', <String, Object?>{
      'id': id,
      'name': name.trim(),
      'slug': TagSlugger.create(name, occupied),
      'color_hex': '#0D7A6F',
      'icon_key': 'label',
      'is_system': 0,
      'created_at_utc': DateTime.now().toUtc().toIso8601String(),
      'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
    });
    return id;
  }

  Future<void> _appendClassificationHistory(
    dynamic executor, {
    required String entityId,
    required String categoryId,
    required String categoryName,
    required String action,
    required String source,
    required String changedAt,
  }) async {
    await executor.insert('classification_history', <String, Object?>{
      'id': UuidValue.v4(),
      'entity_id': entityId,
      'category_id': categoryId,
      'category_name_snapshot': categoryName,
      'action': action,
      'source': source,
      'changed_at_utc': changedAt,
    });
  }

  static Future<bool> _hasTable(dynamic executor, String name) async {
    final rows = (await executor.rawQuery(
      "SELECT name FROM sqlite_master WHERE type IN ('table', 'virtual table') AND name = ?",
      <Object?>[name],
    ) as List);
    return rows.isNotEmpty;
  }
}
