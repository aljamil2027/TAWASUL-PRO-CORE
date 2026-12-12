import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/text/arabic_text_normalizer.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

/// Forwards reads only. Any unexpected DB operation fails this proof.
class _ReadCountingDatabase implements Database {
  final Database delegate;
  int reads = 0;

  _ReadCountingDatabase(this.delegate);

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) {
    reads++;
    return delegate.query(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      whereArgs: whereArgs,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) {
    reads++;
    return delegate.rawQuery(sql, arguments);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Snapshot must only read.');
}

Future<Database> _openDatabase() => databaseFactoryFfi.openDatabase(
  inMemoryDatabasePath,
  options: OpenDatabaseOptions(
    version: DatabaseSchema.version,
    onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
    onCreate: DatabaseSchema.create,
    onUpgrade: DatabaseSchema.upgrade,
  ),
);

Map<String, Object?> _entity(String id, {bool archived = false, String? mergedInto}) =>
    <String, Object?>{
      'id': id,
      'entity_type': 'person',
      'display_name': 'أَحْمَد اصطناعي $id',
      'search_normalized': 'أَحْمَد اصطناعي $id',
      'trust_level': 'unknown',
      'is_archived': archived ? 1 : 0,
      'merged_into_entity_id': mergedInto,
      'notes': '',
      'created_at_utc': '2026-12-12T00:00:00Z',
      'updated_at_utc': '2026-12-12T00:00:00Z',
      'revision': 1,
    };

Map<String, Object?> _phone(
  String id,
  String entityId,
  String number, {
  bool active = true,
  int position = 0,
}) => <String, Object?>{
  'id': id,
  'entity_id': entityId,
  'label': 'mobile',
  'raw_number': number,
  'normalized_e164': number,
  'is_active': active ? 1 : 0,
  'status': active ? 'active' : 'inactive',
  'position': position,
  'created_at_utc': '2026-12-12T00:00:00Z',
  'updated_at_utc': '2026-12-12T00:00:00Z',
};

// The d1ee00a reader, retained ONLY as a small-fixture equivalence oracle.
Future<List<ExistingEntityForDuplicate>> _baselineSnapshot(Database db) async {
  final entities = await db.query(
    'entities',
    columns: <String>['id', 'display_name', 'search_normalized'],
    where: 'is_archived = 0 AND merged_into_entity_id IS NULL',
    orderBy: 'updated_at_utc DESC',
  );
  final result = <ExistingEntityForDuplicate>[];
  for (final entity in entities) {
    final phones = await db.query(
      'entity_phones',
      columns: <String>['normalized_e164'],
      where: 'entity_id = ? AND is_active = 1',
      whereArgs: <Object?>[entity['id']],
    );
    result.add(
      ExistingEntityForDuplicate(
        id: entity['id']! as String,
        displayName: entity['display_name'] as String? ?? '',
        normalizedName: ArabicTextNormalizer.normalize(
          entity['search_normalized'] as String? ?? entity['display_name'] as String? ?? '',
        ),
        normalizedPhones: phones
            .map((phone) => phone['normalized_e164'] as String? ?? '')
            .where((phone) => phone.isNotEmpty)
            .toList(growable: false),
      ),
    );
  }
  return result;
}

void _pass(String name) {
  // Static test labels only; this line is emitted after the assertions.
  // ignore: avoid_print
  print('IMPORT_TEST_PASS test/core/import/import_duplicate_snapshot_test.dart: $name');
}

void main() {
  setUpAll(sqfliteFfiInit);

  test(
    'B2 duplicateSnapshot bulk read excludes soft-merged and archived entities with identical active phones',
    () async {
      final db = await _openDatabase();
      try {
        final batch = db.batch();
        for (var index = 0; index < 250; index++) {
          final id = 'visible-$index';
          batch.insert('entities', _entity(id));
          batch.insert(
            'entity_phones',
            _phone('phone-a-$index', id, '+96777${index.toString().padLeft(7, '0')}', position: 10),
          );
          batch.insert(
            'entity_phones',
            _phone('phone-b-$index', id, '+96773${index.toString().padLeft(7, '0')}', position: 0),
          );
          batch.insert(
            'entity_phones',
            _phone(
              'inactive-$index',
              id,
              '+96771${index.toString().padLeft(7, '0')}',
              active: false,
            ),
          );
        }
        batch.insert('entities', _entity('no-phone'));
        batch.insert('entities', _entity('empty-phone'));
        batch.insert('entity_phones', _phone('empty', 'empty-phone', ''));
        batch.insert('entities', _entity('archived', archived: true));
        batch.insert('entity_phones', _phone('archived-phone', 'archived', '+967777111111'));
        // Deliberately NOT archived: only B2's merged_into_entity_id filter can
        // hide this absorbed entity and its still-active historical phone.
        batch.insert('entities', _entity('absorbed', mergedInto: 'visible-0'));
        batch.insert('entity_phones', _phone('absorbed-phone', 'absorbed', '+967777222222'));
        await batch.commit(noResult: true);

        final expected = await _baselineSnapshot(db);
        final counting = _ReadCountingDatabase(db);
        final actual = await ImportRepository(counting).duplicateSnapshot();
        expect(counting.reads, 2);
        expect(
          actual.map((entity) => entity.toJson()).toList(),
          expected.map((entity) => entity.toJson()).toList(),
        );
        expect(actual, hasLength(252));
        expect(actual.map((entity) => entity.id), isNot(contains('absorbed')));
        expect(actual.map((entity) => entity.id), isNot(contains('archived')));
        expect(
          actual.expand((entity) => entity.normalizedPhones),
          isNot(contains('+967777222222')),
        );
        expect(actual.firstWhere((entity) => entity.id == 'no-phone').normalizedPhones, isEmpty);
        expect(actual.firstWhere((entity) => entity.id == 'empty-phone').normalizedPhones, isEmpty);
        expect(
          actual.firstWhere((entity) => entity.id == 'visible-1').normalizedPhones,
          hasLength(2),
        );
        final hidden = (await db.query(
          'entities',
          where: 'id = ?',
          whereArgs: <Object?>['absorbed'],
        )).single;
        expect(hidden['is_archived'], 0);
        expect(hidden['merged_into_entity_id'], 'visible-0');
        _pass(
          'B2 duplicateSnapshot bulk read excludes soft-merged and archived entities with identical active phones',
        );
      } finally {
        await db.close();
      }
    },
  );

  test('duplicateSnapshot query count is constant for one and five thousand entities', () async {
    final db = await _openDatabase();
    try {
      await db.insert('entities', _entity('first'));
      await db.insert('entity_phones', _phone('first-phone', 'first', '+967777123456'));
      final counting = _ReadCountingDatabase(db);
      expect(await ImportRepository(counting).duplicateSnapshot(), hasLength(1));
      expect(counting.reads, 2);
      final batch = db.batch();
      for (var index = 1; index < 5000; index++) {
        final id = 'bulk-$index';
        batch.insert('entities', _entity(id));
        batch.insert(
          'entity_phones',
          _phone('bulk-phone-$index', id, '+96777${index.toString().padLeft(7, '0')}'),
        );
      }
      await batch.commit(noResult: true);
      counting.reads = 0;
      final snapshot = await ImportRepository(counting).duplicateSnapshot();
      expect(snapshot, hasLength(5000));
      expect(snapshot.every((entity) => entity.normalizedPhones.length == 1), isTrue);
      expect(counting.reads, 2);
      _pass('duplicateSnapshot query count is constant for one and five thousand entities');
    } finally {
      await db.close();
    }
  });
}
