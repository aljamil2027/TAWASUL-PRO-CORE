import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/identity/soft_merge_repository.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/classification/data/bulk_contact_exporter.dart';
import 'package:tawasul_pro/features/classification/data/classification_repository.dart';
import 'package:tawasul_pro/features/classification/data/classification_rules_repository.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
import 'package:tawasul_pro/features/classification/domain/classification_rule_engine.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';

void main() {
  setUpAll(() => sqfliteFfiInit());

  Future<Database> openDatabase() => databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          singleInstance: false,
          version: DatabaseSchema.version,
          onConfigure: (database) async => database.execute('PRAGMA foreign_keys = ON'),
          onCreate: DatabaseSchema.create,
          onUpgrade: DatabaseSchema.upgrade,
        ),
      );

  test('tags metadata migration adds exactly two idempotent columns without altering constraints', () async {
    final database = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await database.execute('''
CREATE TABLE tags (
 id TEXT PRIMARY KEY,
 name TEXT NOT NULL UNIQUE,
 slug TEXT NOT NULL UNIQUE,
 color_hex TEXT NOT NULL DEFAULT '#0D7A6F',
 icon_key TEXT NOT NULL DEFAULT 'label',
 is_system INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
 created_at_utc TEXT NOT NULL,
 sync_status TEXT NOT NULL DEFAULT 'local'
)
''');
      await database.insert('tags', <String, Object?>{
        'id': 'existing', 'name': 'existing', 'slug': 'existing', 'created_at_utc': '2026-01-01T00:00:00Z',
      });
      final before = (await database.rawQuery('PRAGMA table_info(tags)')).map((row) => row['name']).toSet();
      final indexesBefore = await database.rawQuery("PRAGMA index_list('tags')");
      await DatabaseSchema.ensureSprint3AColumns(database);
      await DatabaseSchema.ensureSprint3AColumns(database);
      final info = await database.rawQuery('PRAGMA table_info(tags)');
      final after = info.map((row) => row['name']).toSet();
      expect(after.difference(before), <String>{'sort_order', 'updated_at_utc'});
      final sort = info.singleWhere((row) => row['name'] == 'sort_order');
      final updated = info.singleWhere((row) => row['name'] == 'updated_at_utc');
      expect(sort['notnull'], 1);
      expect(sort['dflt_value'], '0');
      expect(updated['notnull'], 0);
      expect(await database.rawQuery("PRAGMA index_list('tags')"), hasLength(indexesBefore.length));
      expect((await database.query('tags')).single['name'], 'existing');
    } finally {
      await database.close();
    }
  });

  test('C9 production-shaped migration preserves 4300 entities and 900 phones across idempotent adoption', () async {
    final directory = await Directory.systemTemp.createTemp('sprint3a_migration_');
    final databasePath = '${directory.path}/production.sqlite';
    Future<Database> openPersistent() => databaseFactoryFfi.openDatabase(
          databasePath,
          options: OpenDatabaseOptions(
            singleInstance: false,
            version: DatabaseSchema.version,
            onConfigure: (database) async => database.execute('PRAGMA foreign_keys = ON'),
            onCreate: DatabaseSchema.create,
            onUpgrade: DatabaseSchema.upgrade,
          ),
        );
    var database = await openPersistent();
    try {
      await database.delete('tags');
      for (final tag in <Map<String, Object?>>[
        <String, Object?>{
          'id': 'old-vip', 'name': 'شخصيات مهمة', 'slug': 'vip-legacy',
          'color_hex': '#112233', 'icon_key': 'star', 'is_system': 0,
          'created_at_utc': '2024-01-01T00:00:00Z',
        },
        <String, Object?>{
          'id': 'old-school', 'name': 'زملاء الدراسة', 'slug': 'school-study',
          'color_hex': '#112233', 'icon_key': 'school', 'is_system': 0,
          'created_at_utc': '2024-01-01T00:00:00Z',
        },
        <String, Object?>{
          'id': 'old-family', 'name': 'العائلة', 'slug': 'family-legacy',
          'color_hex': '#112233', 'icon_key': 'home', 'is_system': 0,
          'created_at_utc': '2024-01-01T00:00:00Z',
        },
      ]) {
        await database.insert('tags', tag);
      }
      for (var start = 0; start < 4300; start += 400) {
        final batch = database.batch();
        final stop = start + 400 < 4300 ? start + 400 : 4300;
        for (var index = start; index < stop; index++) {
          batch.insert('entities', <String, Object?>{
            'id': 'migration-entity-$index', 'entity_type': 'person',
            'display_name': 'جهة $index', 'search_normalized': 'جهة $index',
            'trust_level': 'unknown', 'is_archived': 0, 'notes': 'preserved-$index',
            'created_at_utc': '2026-01-01T00:00:00Z',
            'updated_at_utc': '2026-01-01T00:00:00Z', 'revision': 1,
          });
          if (index < 900) {
            batch.insert('entity_phones', <String, Object?>{
              'id': 'migration-phone-$index', 'entity_id': 'migration-entity-$index',
              'raw_number': '0777${index.toString().padLeft(7, '0')}',
              'normalized_e164': '+967777${index.toString().padLeft(7, '0')}',
              'created_at_utc': '2026-01-01T00:00:00Z',
              'updated_at_utc': '2026-01-01T00:00:00Z',
            });
          }
        }
        await batch.commit(noResult: true);
      }
      for (var index = 0; index < 3; index++) {
        await database.insert('classification_history', <String, Object?>{
          'id': 'migration-history-$index', 'entity_id': 'migration-entity-$index',
          'category_name_snapshot': 'قديمة $index', 'action': 'assigned',
          'source': 'manual', 'changed_at_utc': '2026-01-01T00:00:00Z',
        });
      }
      final beforeEntities = (await database.rawQuery('SELECT COUNT(*) AS n FROM entities')).single['n'];
      final beforePhones = (await database.rawQuery('SELECT COUNT(*) AS n FROM entity_phones')).single['n'];
      final beforeHistory = (await database.rawQuery('SELECT COUNT(*) AS n FROM classification_history')).single['n'];
      var backupCalls = 0;
      final first = await DatabaseSchema.prepareAndAdoptSprint3ACategories(
        database,
        createBackup: () async {
          backupCalls++;
          expect(await database.query('app_settings', where: 'key = ?', whereArgs: const <Object?>['sprint3a_categories_seeded_v1']), isEmpty);
          expect((await database.rawQuery('SELECT COUNT(*) AS n FROM tags')).single['n'], 3);
        },
      );
      expect(backupCalls, 1);
      expect(first['adopted'], greaterThanOrEqualTo(1));
      expect(first['added'], greaterThanOrEqualTo(1));
      await database.close();
      database = await openPersistent();
      final second = await DatabaseSchema.prepareAndAdoptSprint3ACategories(
        database,
        createBackup: () async => fail('The second open must be idempotent and must not back up again.'),
      );
      expect(second, <String, int>{'adopted': 0, 'added': 0});
      expect(backupCalls, 1);
      expect((await database.rawQuery('SELECT COUNT(*) AS n FROM entities')).single['n'], beforeEntities);
      expect((await database.rawQuery('SELECT COUNT(*) AS n FROM entity_phones')).single['n'], beforePhones);
      expect((await database.rawQuery('SELECT COUNT(*) AS n FROM classification_history')).single['n'], beforeHistory);
      expect((await database.query('tags', where: 'id = ?', whereArgs: const <Object?>['old-vip'])).single['name'], 'شخصيات مهمة');
      expect((await database.query('tags', where: 'name = ?', whereArgs: const <Object?>['الشخصيات المهمة'])), isEmpty);
      expect((await database.query('tags', where: 'id = ?', whereArgs: const <Object?>['old-school'])).single['name'], 'زملاء الدراسة');
      expect((await database.query('tags', where: 'id = ?', whereArgs: const <Object?>['old-family'])).single['name'], 'العائلة');
      final integrity = (await database.rawQuery('PRAGMA integrity_check')).single.values.first;
      expect(integrity, 'ok');
      // ignore: avoid_print
      print('SPRINT3A_MIGRATION entities=$beforeEntities phones=$beforePhones adopted=${first['adopted']} added=${first['added']} idempotent=true integrity_check=$integrity');
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C9 production-shaped pre-seed backup, in-place adoption, and idempotent reopen');
    } finally {
      await database.close();
      await directory.delete(recursive: true);
    }

    final failClosed = await openDatabase();
    try {
      await failClosed.insert('tags', <String, Object?>{
        'id': 'backup-gate-legacy', 'name': 'تصنيف قديم', 'slug': 'backup-gate-legacy',
        'created_at_utc': '2024-01-01T00:00:00Z',
      });
      final before = await failClosed.rawQuery('SELECT COUNT(*) AS n FROM tags');
      await expectLater(
        DatabaseSchema.prepareAndAdoptSprint3ACategories(
          failClosed,
          createBackup: () async => throw StateError('synthetic backup failure'),
        ),
        throwsStateError,
      );
      expect((await failClosed.rawQuery('SELECT COUNT(*) AS n FROM tags')).single['n'], before.single['n']);
      expect(await failClosed.query('app_settings', where: 'key = ?', whereArgs: const <Object?>['sprint3a_categories_seeded_v1']), isEmpty);
    } finally {
      await failClosed.close();
    }
  });

  test('C5 all Sprint 3A consumers exclude archived and soft-merged entities and keep rollback flag zero', () async {
    final database = await openDatabase();
    final directory = await Directory.systemTemp.createTemp('sprint3a_c5_');
    try {
      await database.delete('tags');
      await DatabaseSchema.prepareAndAdoptSprint3ACategories(database, createBackup: () async {});
      await DatabaseSchema.ensureSprint3ARuleSchema(database);
      await database.insert('app_settings', <String, Object?>{
        'key': 'allow_append_only_rollback', 'value': '0', 'updated_at_utc': '2026-01-01T00:00:00Z',
      });
      final identity = IdentityRepository(database);
      final activeId = await identity.create(const EntityDraft(displayName: 'مرشح نشط'));
      final archivedId = await identity.create(const EntityDraft(displayName: 'مرشح مؤرشف'));
      final mergedId = await identity.create(const EntityDraft(displayName: 'مرشح مدمج'));
      await database.update('entities', <String, Object?>{'is_archived': 1}, where: 'id = ?', whereArgs: <Object?>[archivedId]);
      await database.update('entities', <String, Object?>{'merged_into_entity_id': activeId}, where: 'id = ?', whereArgs: <Object?>[mergedId]);
      final categories = SqlcipherClassificationRepository(database);
      final counts = await categories.categoryCounts();
      expect(counts['غير مصنف'], 1);
      expect(counts.values.fold<int>(0, (sum, count) => sum + count), 1);
      expect(await categories.countMatching(const WorkshopFilter()), 1);
      expect(await categories.matchingEntityIds(const WorkshopFilter()), <String>[activeId]);
      expect((await categories.list(const WorkshopFilter())).map((contact) => contact.id).toList(), <String>[activeId]);

      final category = (await database.query('tags', columns: <String>['id'], limit: 1)).single['id'] as String;
      final rules = ClassificationRulesRepository(database: database, categories: categories);
      await database.delete('classification_rules');
      await rules.createRule(
        name: 'C5 active only', targetCategoryId: category,
        matchField: 'display_name', matchOperator: 'contains', matchPattern: 'مرشح',
      );
      final scan = await rules.scan();
      expect(scan.eligibleContactsCount, 1);
      expect(scan.suggestions.map((suggestion) => suggestion.entityId).toList(), <String>[activeId]);
      final exporter = BulkContactExporter(database);
      final csv = await exporter.exportCsv(
        directory: directory.path,
        fileName: 'c5.csv',
        entityIds: <String>[activeId, archivedId, mergedId],
      );
      final csvText = await csv.readAsString();
      expect(csvText, contains('مرشح نشط'));
      expect(csvText, isNot(contains('مرشح مؤرشف')));
      expect(csvText, isNot(contains('مرشح مدمج')));
      final flag = await database.query('app_settings', columns: <String>['value'],
          where: 'key = ?', whereArgs: const <Object?>['allow_append_only_rollback']);
      expect(flag.single['value'], '0');
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C5 category counts, uncategorized count, bulk filter, rule scan, suggestion queue, and export exclude merged/archived');
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C6 classification repository, rules, scan, and exporter leave rollback flag at 0');
    } finally {
      await database.close();
      await directory.delete(recursive: true);
    }
  });

  test('C3 category adoption creates nineteen assignable categories and computed uncategorized count', () async {
    final database = await openDatabase();
    try {
      await database.delete('tags');
      await DatabaseSchema.prepareAndAdoptSprint3ACategories(database, createBackup: () async {});
      final count = await database.rawQuery('SELECT COUNT(*) AS n FROM tags WHERE is_system = 1');
      expect(count.single['n'], 19);
      expect(await database.query('tags', where: 'name = ?', whereArgs: const <Object?>['غير مصنف']), isEmpty);
      final identity = IdentityRepository(database);
      final active = await identity.create(const EntityDraft(displayName: 'نشط'));
      final archived = await identity.create(const EntityDraft(displayName: 'مؤرشف'));
      final merged = await identity.create(const EntityDraft(displayName: 'مدمج'));
      await database.update('entities', <String, Object?>{'is_archived': 1}, where: 'id = ?', whereArgs: <Object?>[archived]);
      await database.update('entities', <String, Object?>{'merged_into_entity_id': active}, where: 'id = ?', whereArgs: <Object?>[merged]);
      final repository = SqlcipherClassificationRepository(database);
      final counts = await repository.categoryCounts();
      expect(counts['غير مصنف'], 1);
      expect(counts.values.fold<int>(0, (sum, item) => sum + item), 1);

      final indexes = await database.rawQuery("PRAGMA index_list('entity_tags')");
      // ignore: avoid_print
      print('SPRINT3A_ENTITY_TAGS_INDEXES ${indexes.map((row) => row['name']).toList()}');
      final plan = await database.rawQuery('EXPLAIN QUERY PLAN ${SqlcipherClassificationRepository.categoryCountsSql}');
      // ignore: avoid_print
      print('SPRINT3A_ENTITY_TAGS_EXPLAIN_QUERY_PLAN $plan');
      expect(indexes, isNotEmpty);
      expect(indexes.map((row) => row['name']), contains('idx_entity_tags_tag'));
      expect(plan, isNotEmpty);
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C3 adopted taxonomy, counts, indexes, and query plan');
    } finally {
      await database.close();
    }
  });

  test('C6 append-only history blocks ordinary mutation and permits only scoped import rollback override', () async {
    final database = await openDatabase();
    try {
      final entityId = await IdentityRepository(database).create(const EntityDraft(displayName: 'History guard'));
      await database.insert('classification_history', <String, Object?>{
        'id': 'append-only-row', 'entity_id': entityId, 'category_name_snapshot': 'قديم',
        'action': 'assigned', 'source': 'manual', 'changed_at_utc': '2026-01-01T00:00:00Z',
      });
      await database.insert('app_settings', <String, Object?>{
        'key': 'allow_append_only_rollback', 'value': '0', 'updated_at_utc': '2026-01-01T00:00:00Z',
      });
      await expectLater(
        database.update('classification_history', <String, Object?>{'note': 'changed'}, where: 'id = ?', whereArgs: const <Object?>['append-only-row']),
        throwsA(anything),
      );
      await expectLater(
        database.delete('classification_history', where: 'id = ?', whereArgs: const <Object?>['append-only-row']),
        throwsA(anything),
      );
      expect((await database.query('classification_history')).single['note'], '');
      await database.update('app_settings', <String, Object?>{
        'value': '1', 'updated_at_utc': '2026-01-02T00:00:00Z',
      }, where: 'key = ?', whereArgs: const <Object?>['allow_append_only_rollback']);
      await database.update('classification_history', <String, Object?>{'note': 'rollback-only'}, where: 'id = ?', whereArgs: const <Object?>['append-only-row']);
      await database.delete('classification_history', where: 'id = ?', whereArgs: const <Object?>['append-only-row']);
      await database.update('app_settings', <String, Object?>{
        'value': '0', 'updated_at_utc': '2026-01-03T00:00:00Z',
      }, where: 'key = ?', whereArgs: const <Object?>['allow_append_only_rollback']);
      final flag = await database.query('app_settings', columns: <String>['value'], where: 'key = ?', whereArgs: const <Object?>['allow_append_only_rollback']);
      expect(flag.single['value'], '0');
      expect(await database.query('classification_history'), isEmpty);
      // ignore: avoid_print
      print('SPRINT3A_C6 classification_history UPDATE=blocked DELETE=blocked override=allowed flag_after=0');
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C6 append-only triggers honor import-only rollback override');
    } finally {
      await database.close();
    }
  });

  test('5-tier single and bulk trust map to existing CHECK values and preserve append-only history', () async {
    final database = await openDatabase();
    try {
      await database.insert('app_settings', <String, Object?>{
        'key': 'allow_append_only_rollback', 'value': '0', 'updated_at_utc': '2024-01-01T00:00:00Z',
      });
      final identity = IdentityRepository(database);
      final one = await identity.create(const EntityDraft(displayName: 'أ'));
      final two = await identity.create(const EntityDraft(displayName: 'ب'));
      final archived = await identity.create(const EntityDraft(displayName: 'ج'));
      final merged = await identity.create(const EntityDraft(displayName: 'د'));
      await database.update('entities', <String, Object?>{'is_archived': 1}, where: 'id = ?', whereArgs: <Object?>[archived]);
      await database.update('entities', <String, Object?>{'merged_into_entity_id': one}, where: 'id = ?', whereArgs: <Object?>[merged]);
      await identity.setTrustLevel(one, level: TrustLevel.veryTrusted);
      final originalHistory = await database.rawQuery('SELECT id, new_level FROM contact_trust_history WHERE entity_id = ?', <Object?>[one]);
      final changed = await identity.setTrustLevelBatch(<String>[two, archived, merged], level: TrustLevel.trusted);
      expect(changed, 1);
      expect(await identity.setTrustLevelBatch(<String>[one], level: TrustLevel.unknown), 1);
      final history = await database.rawQuery('SELECT id, new_level FROM contact_trust_history WHERE entity_id = ? ORDER BY rowid', <Object?>[one]);
      expect(history.take(originalHistory.length).toList(), originalHistory);
      expect(history.map((row) => row['new_level']), <String>['very_trusted', 'unknown']);
      final twoRow = (await database.query('entities', where: 'id = ?', whereArgs: <Object?>[two])).single;
      expect(twoRow['trust_level'], 'trusted');
      final flag = await database.query('app_settings', columns: <String>['value'], where: 'key = ?', whereArgs: const <Object?>['allow_append_only_rollback']);
      expect(flag.single['value'], '0');
      // ignore: avoid_print
      print('SPRINT3A_C6 allow_append_only_rollback=${flag.single['value']}');
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS 5-tier single and bulk trust history');
    } finally {
      await database.close();
    }
  });

  test('rule evaluation formula remains exact at N=5000 and N=10000', () async {
    final rule = ClassificationRuleDto(
      id: 'scale-rule', name: 'قواعد', targetCategoryId: 'scale-category',
      targetCategoryName: 'فئة', matchField: 'display_name', matchOperator: 'contains',
      matchPattern: 'مشترك', appliesTo: null, priority: 0, isEnabled: true,
    );
    final evidence = <String>[];
    for (final count in <int>[5000, 10000]) {
      final contacts = List<ClassificationContactDto>.generate(count, (index) => ClassificationContactDto(
        id: 'scale-$index', entityType: 'person', displayName: 'مشترك $index',
        organization: '', jobTitle: '', city: '', email: '', notes: '',
        activePhoneRaw: const <String>[], activePhoneNormalized: const <String>[],
        assignedCategoryIds: index % 10 == 0 ? const <String>['scale-category'] : const <String>[],
        dismissedRuleIds: index % 20 == 1 ? const <String>['scale-rule'] : const <String>[],
      ));
      final assigned = (count + 9) ~/ 10;
      final dismissed = (count - 1) ~/ 20 + 1;
      final result = await evaluateRulesInIsolate(
        contacts: contacts,
        rules: <ClassificationRuleDto>[rule],
        alreadyAssignedPairs: assigned,
        dismissedPairs: dismissed,
      );
      expect(result.formulaIsExact, isTrue);
      expect(result.ruleEvaluations, count - assigned - dismissed);
      evidence.add('N=$count ruleEvaluations=${result.ruleEvaluations} expected=${count - assigned - dismissed} formulaIsExact=${result.formulaIsExact}');
    }
    // ignore: avoid_print
    print('CLASSIFICATION_SKEW_SCALE ${evidence.join(' ')}');
  });

  test('VCF CATEGORIES deduplicate Arabic-normalized names', () {
    const vcf = '''
BEGIN:VCARD
VERSION:3.0
FN:Example
TEL:07770000000
CATEGORIES:الأصدقاء,الاصدقاء,عمل
END:VCARD
''';
    final rows = ImportParsers.parseVcf(vcf);
    expect(rows.single.tags, <String>['الأصدقاء', 'عمل']);
  });

  test('C14 isolate rule matching orders strength and honors standalone tokens, phones, and entity type', () async {
    final contact = ClassificationContactDto(
      id: 'entity-1', entityType: 'person', displayName: 'د. أحمد صالح', organization: '',
      jobTitle: 'جامعة', city: '', email: '', notes: '',
      activePhoneRaw: const <String>['07770000000', '*123#'],
      activePhoneNormalized: const <String>['+967777000000'],
      assignedCategoryIds: const <String>[], dismissedRuleIds: const <String>[],
    );
    ClassificationRuleDto rule(String id, String field, String matchOperator, String pattern, {String? appliesTo, String? category}) =>
        ClassificationRuleDto(
          id: id, name: id, targetCategoryId: category ?? id, targetCategoryName: category ?? id,
          matchField: field, matchOperator: matchOperator, matchPattern: pattern,
          appliesTo: appliesTo, priority: 0, isEnabled: true,
        );
    final rules = <ClassificationRuleDto>[
      rule('exact', 'display_name', 'equals', 'د. أحمد صالح'),
      rule('starts', 'display_name', 'starts_with', 'د.'),
      rule('contains', 'display_name', 'contains', 'أحمد'),
      rule('honorific', 'display_name', 'honorific_match', 'د.'),
      rule('embedded', 'display_name', 'honorific_match', 'محمد'),
      rule('ussd', 'phone_syntax_class', 'equals', 'ussdServiceCode'),
      rule('university-guard', 'job_title', 'contains', 'جامعة', appliesTo: 'organization'),
    ];
    final result = await evaluateRulesInIsolate(
      contacts: <ClassificationContactDto>[contact],
      rules: rules,
      alreadyAssignedPairs: 0,
      dismissedPairs: 0,
    );
    expect(result.formulaIsExact, isTrue);
    expect(result.ruleEvaluations, 7);
    final byRule = <String, ClassificationSuggestion>{for (final item in result.suggestions) item.ruleId: item};
    expect(byRule['exact']?.matchStrength, MatchStrength.equals);
    expect(byRule['starts']?.matchStrength, MatchStrength.startsWith);
    expect(byRule['contains']?.matchStrength, MatchStrength.contains);
    expect(byRule['honorific']?.matchStrength, MatchStrength.equals);
    expect(byRule.containsKey('embedded'), isFalse);
    expect(byRule.containsKey('ussd'), isTrue);
    expect(byRule.containsKey('university-guard'), isFalse);
    expect(result.groupedCategoryCounts, isNotEmpty);
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS C14 deterministic isolate matching and match-strength ordering');
  });

  test('C10-3A undo skips deleted categories and partial restore is rename-safe by tag id', () async {
    final database = await openDatabase();
    try {
      final identity = IdentityRepository(database);
      final survivor = await identity.create(const EntityDraft(displayName: 'Survivor'));
      final absorbed = await identity.create(const EntityDraft(displayName: 'Absorbed'));
      const categoryId = 'merge-category';
      await database.insert('tags', <String, Object?>{
        'id': categoryId, 'name': 'قبل الدمج', 'slug': categoryId,
        'color_hex': '#0D7A6F', 'icon_key': 'label', 'is_system': 0,
        'created_at_utc': '2026-01-01T00:00:00Z',
      });
      await database.insert('entity_tags', <String, Object?>{'entity_id': absorbed, 'tag_id': 'merge-category'});
      final mergeRepository = SoftMergeRepository(database);
      final mergeId = await mergeRepository.merge(survivorId: survivor, absorbedId: absorbed);
      await database.update('tags', <String, Object?>{'name': 'بعد إعادة التسمية'}, where: 'id = ?', whereArgs: <Object?>[categoryId]);
      final restore = await mergeRepository.restoreAbsorbedOnly(mergeId);
      expect(restore.skippedItems, isEmpty);
      final link = await database.query('entity_tags', where: 'entity_id = ? AND tag_id = ?', whereArgs: <Object?>[absorbed, categoryId]);
      expect(link, hasLength(1));

      final secondAbsorbed = await identity.create(const EntityDraft(displayName: 'Removed category record'));
      await database.insert('entity_tags', <String, Object?>{'entity_id': secondAbsorbed, 'tag_id': categoryId});
      final secondMerge = await mergeRepository.merge(survivorId: survivor, absorbedId: secondAbsorbed);
      await database.delete('tags', where: 'id = ?', whereArgs: <Object?>[categoryId]);
      final undo = await mergeRepository.undoMerge(secondMerge);
      expect(undo.skippedItems, hasLength(1));
      expect(undo.skippedItems.single.type, 'tag');
      expect(await database.query('entity_tags', where: 'tag_id = ?', whereArgs: <Object?>[categoryId]), isEmpty);
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C10-3A rename-safe partial undo and deleted-category skip');
    } finally {
      await database.close();
    }
  });

  test('C10-3A survivor classification history reads a chained merge tree without mutating rows', () async {
    final database = await openDatabase();
    try {
      final identity = IdentityRepository(database);
      final entityA = await identity.create(const EntityDraft(displayName: 'A'));
      final entityB = await identity.create(const EntityDraft(displayName: 'B'));
      final entityC = await identity.create(const EntityDraft(displayName: 'C'));
      await database.insert('classification_history', <String, Object?>{
        'id': 'history-a', 'entity_id': entityA, 'category_name_snapshot': 'قديم',
        'action': 'assigned', 'source': 'manual', 'changed_at_utc': '2026-01-01T00:00:00Z',
      });
      await database.insert('classification_history', <String, Object?>{
        'id': 'history-b', 'entity_id': entityB, 'category_name_snapshot': 'وسط',
        'action': 'assigned', 'source': 'manual', 'changed_at_utc': '2026-01-02T00:00:00Z',
      });
      final merge = SoftMergeRepository(database);
      await merge.merge(survivorId: entityB, absorbedId: entityA);
      await merge.merge(survivorId: entityC, absorbedId: entityB);
      final before = await database.query('classification_history', orderBy: 'id');
      final repository = SqlcipherClassificationRepository(database);
      final history = await repository.classificationHistoryFor(entityC);
      expect(history.map((row) => row['id']), containsAll(<String>['history-a', 'history-b']));
      expect(await merge.historyEntityIds(entityC), containsAll(<String>[entityA, entityB, entityC]));
      expect(await database.query('classification_history', orderBy: 'id'), before);
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS C10-3A chained merge-history read without mutation');
    } finally {
      await database.close();
    }
  });

  test('Bulk exporter writes RFC 4180 CSV and vCard 3.0 for active non-merged entities only', () async {
    final database = await openDatabase();
    final directory = await Directory.systemTemp.createTemp('sprint3a_export_');
    try {
      final identity = IdentityRepository(database);
      final active = await identity.create(const EntityDraft(
        displayName: 'أحمد, "الأول"', notes: 'سطر\nثانٍ',
        phones: <PhoneDraft>[PhoneDraft(rawNumber: '0777123456')],
      ));
      final archived = await identity.create(const EntityDraft(displayName: 'أرشيف'));
      final merged = await identity.create(const EntityDraft(displayName: 'مدمج'));
      await database.update('entities', <String, Object?>{'is_archived': 1}, where: 'id = ?', whereArgs: <Object?>[archived]);
      await database.update('entities', <String, Object?>{'merged_into_entity_id': active}, where: 'id = ?', whereArgs: <Object?>[merged]);
      final exporter = BulkContactExporter(database);
      final csv = await exporter.exportCsv(directory: directory.path, fileName: 'جهات.csv', entityIds: <String>[active, archived, merged]);
      final csvBytes = await csv.readAsBytes();
      expect(csvBytes.take(3), <int>[0xEF, 0xBB, 0xBF]);
      final csvText = utf8.decode(csvBytes.skip(3).toList());
      expect(csvText, contains('"أحمد, ""الأول"""'));
      expect(csvText, isNot(contains('أرشيف')));
      expect(csvText, isNot(contains('مدمج')));
      final vcf = await exporter.exportVcf(directory: directory.path, fileName: 'جهات.vcf', entityIds: <String>[active, archived, merged]);
      final vcfText = await vcf.readAsString();
      expect(vcfText, contains('VERSION:3.0'));
      expect(vcfText, contains(r'FN:أحمد\, "الأول"'));
      expect(RegExp('BEGIN:VCARD').allMatches(vcfText), hasLength(1));
      // ignore: avoid_print
      print('SPRINT3A_TEST_PASS Bulk Control Center CSV and VCF export excludes archived and merged');
    } finally {
      await database.close();
      await directory.delete(recursive: true);
    }
  });
}
