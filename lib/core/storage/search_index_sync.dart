import '../text/arabic_text_normalizer.dart';
import 'database_schema.dart';

/// Keeps the FTS5 virtual table (or its LIKE fallback) in step with bulk
/// workflow writes. It accepts a `Database` or a live `Transaction` so every
/// caller can refresh search rows inside the same atomic operation.
class SearchIndexSynchronizer {
  const SearchIndexSynchronizer._();

  static Future<void> refresh(dynamic executor, Iterable<String> entityIds) async {
    final uniqueIds = entityIds.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) {
      return;
    }
    final hasFts5 = await DatabaseSchema.hasFts5(executor);
    final hasFallback = !hasFts5 && await _hasTable(executor, 'entities_search_index');
    if (!hasFts5 && !hasFallback) {
      return;
    }
    final now = DateTime.now().toUtc().toIso8601String();
    for (final ids in _chunks(uniqueIds, 500)) {
      final placeholders = List<String>.filled(ids.length, '?').join(', ');
      final entityRows = (await executor.query(
        'entities',
        where: 'id IN ($placeholders)',
        whereArgs: ids,
      ) as List)
          .cast<Map<String, Object?>>();
      final profileRows = (await executor.query(
        'person_profiles',
        where: 'entity_id IN ($placeholders)',
        whereArgs: ids,
      ) as List)
          .cast<Map<String, Object?>>();
      final tagRows = (await executor.rawQuery(
        'SELECT et.entity_id AS entity_id, t.name AS name '
        'FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id '
        'WHERE et.entity_id IN ($placeholders)',
        ids,
      ) as List)
          .cast<Map<String, Object?>>();

      final profilesById = <String, Map<String, Object?>>{};
      for (final row in profileRows) {
        final id = row['entity_id'] as String?;
        if (id != null) {
          profilesById[id] = row;
        }
      }
      final tagsByEntity = <String, List<String>>{};
      for (final row in tagRows) {
        final id = row['entity_id'] as String?;
        final name = row['name'] as String? ?? '';
        if (id != null && name.isNotEmpty) {
          tagsByEntity.putIfAbsent(id, () => <String>[]).add(name);
        }
      }

      for (final entity in entityRows) {
        final id = entity['id'] as String?;
        if (id == null) {
          continue;
        }
        final profile = profilesById[id] ?? const <String, Object?>{};
        final tagNames = tagsByEntity[id] ?? const <String>[];
        final displayName = ArabicTextNormalizer.normalize(entity['display_name'] as String? ?? '');
        final nickname = ArabicTextNormalizer.normalize(profile['nickname'] as String? ?? '');
        final organization = ArabicTextNormalizer.normalize(profile['organization_name'] as String? ?? '');
        final city = ArabicTextNormalizer.normalize(profile['city'] as String? ?? '');
        final notes = ArabicTextNormalizer.normalize(entity['notes'] as String? ?? '');
        final tags = ArabicTextNormalizer.normalize(tagNames.join(' '));
        final searchText = '$displayName $nickname $organization $city $notes $tags'.trim();
        if (hasFts5) {
          await executor.delete('entities_fts', where: 'entity_id = ?', whereArgs: <Object?>[id]);
          await executor.insert('entities_fts', <String, Object?>{
            'entity_id': id,
            'display_name': displayName,
            'nickname': nickname,
            'organization_name': organization,
            'city': city,
            'notes': notes,
            'tags': tags,
          });
        } else {
          await executor.rawInsert(
            'INSERT OR REPLACE INTO entities_search_index (entity_id, search_text, updated_at_utc) VALUES (?, ?, ?)',
            <Object?>[id, searchText, now],
          );
        }
      }
    }
  }

  static Future<void> removeOrphans(dynamic executor) async {
    if (await DatabaseSchema.hasFts5(executor)) {
      await executor.delete(
        'entities_fts',
        where: 'entity_id NOT IN (SELECT id FROM entities)',
      );
    }
    if (await _hasTable(executor, 'entities_search_index')) {
      await executor.delete(
        'entities_search_index',
        where: 'entity_id NOT IN (SELECT id FROM entities)',
      );
    }
  }

  static Future<bool> _hasTable(dynamic executor, String name) async {
    final rows = (await executor.rawQuery(
      "SELECT name FROM sqlite_master WHERE type IN ('table', 'virtual table') AND name = ?",
      <Object?>[name],
    ) as List);
    return rows.isNotEmpty;
  }

  static Iterable<List<String>> _chunks(List<String> values, int size) sync* {
    for (var start = 0; start < values.length; start += size) {
      final end = start + size > values.length ? values.length : start + size;
      yield values.sublist(start, end);
    }
  }
}
