import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/uuid_value.dart';
import '../../../core/storage/database_schema.dart';
import '../../../core/storage/search_index_sync.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../../import/data/import_repository.dart';
import '../domain/classification_models.dart';

abstract class ClassificationRepository {
  Future<List<WorkshopContact>> list(WorkshopFilter filter);

  Future<ClassificationBatchResult> applyBatch({
    required List<String> entityIds,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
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
        if (filter.prefix.isNotEmpty) {
          where.add(
            'EXISTS (SELECT 1 FROM entity_phones ep WHERE ep.entity_id = e.id '
            'AND ep.is_active = 1 AND substr(ep.normalized_e164, 1, length(?)) = ?)',
          );
          args.add(filter.prefix);
          args.add(filter.prefix);
        }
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
  Future<ClassificationBatchResult> applyBatch({
    required List<String> entityIds,
    required ClassificationAction action,
    String? tagName,
    String? fromTagName,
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

    for (final chunk in ImportSqlLimits.chunkValues(uniqueIds)) {
      await database.transaction<void>((transaction) async {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        final batch = transaction.batch();
        if (action == ClassificationAction.clear) {
          batch.delete(
            'entity_tags',
            where: 'entity_id IN ($placeholders)',
            whereArgs: chunk,
          );
        } else {
          final tagId = await _resolveTagId(transaction, resolvedTagName);
          if (action == ClassificationAction.move) {
            final sourceName = fromTagName?.trim() ?? '';
            if (sourceName.isNotEmpty) {
              final sourceTagId = await _resolveTagId(transaction, sourceName);
              batch.delete(
                'entity_tags',
                where: 'entity_id IN ($placeholders) AND tag_id = ?',
                whereArgs: <Object?>[...chunk, sourceTagId],
              );
            } else {
              batch.delete(
                'entity_tags',
                where: 'entity_id IN ($placeholders)',
                whereArgs: chunk,
              );
            }
          }
          for (final id in chunk) {
            batch.rawInsert(
              'INSERT OR IGNORE INTO entity_tags (entity_id, tag_id) VALUES (?, ?)',
              <Object?>[id, tagId],
            );
          }
        }
        batch.rawUpdate(
          'UPDATE entities SET updated_at_utc = ?, revision = revision + 1 '
          'WHERE id IN ($placeholders)',
          <Object?>[DateTime.now().toUtc().toIso8601String(), ...chunk],
        );
        await batch.commit(noResult: true);
        await SearchIndexSynchronizer.refresh(transaction, chunk);
      });
    }
    return ClassificationBatchResult(
      action: action,
      tagName: resolvedTagName,
      affectedCount: uniqueIds.length,
    );
  }

  Future<String> _resolveTagId(dynamic executor, String name) async {
    final rows = (await executor.query(
      'tags',
      columns: <String>['id'],
      where: 'name = ?',
      whereArgs: <Object?>[name],
      limit: 1,
    ) as List)
        .cast<Map<String, Object?>>();
    if (rows.isNotEmpty) {
      return rows.single['id'] as String;
    }
    final id = UuidValue.v4();
    await executor.insert('tags', <String, Object?>{
      'id': id,
      'name': name,
      'slug': 'workflow-${id.substring(0, 8)}',
      'color_hex': '#0D7A6F',
      'icon_key': 'label',
      'is_system': 0,
      'created_at_utc': DateTime.now().toUtc().toIso8601String(),
    });
    return id;
  }

  static Future<bool> _hasTable(dynamic executor, String name) async {
    final rows = (await executor.rawQuery(
      "SELECT name FROM sqlite_master WHERE type IN ('table', 'virtual table') AND name = ?",
      <Object?>[name],
    ) as List);
    return rows.isNotEmpty;
  }
}
