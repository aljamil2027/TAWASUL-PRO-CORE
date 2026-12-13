import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/storage/encrypted_backup.dart';

/// Sprint 1 proof (D): the encrypted backup helper verifies integrity
/// (`PRAGMA cipher_integrity_check` + `PRAGMA integrity_check`), produces a
/// faithful, restorable snapshot, and fails closed on a wrong passphrase.
///
/// Host SQLite has no SQLCipher layer, so the passphrase opener is injected:
/// it reproduces SQLCipher's contract (wrong key ⇒ open throws) exactly the
/// way production behaves, while the real `EncryptedBackupService` logic
/// under test is unchanged.
const _passphrase = 'correct-horse-battery-staple';

PassphraseDatabaseOpener _hostOpener() {
  return (databasePath, passphrase) async {
    if (passphrase != _passphrase) {
      throw BackupPassphraseMismatchException(
        'The supplied passphrase does not match the database key.',
      );
    }
    return databaseFactoryFfi.openDatabase(databasePath);
  };
}

void main() {
  sqfliteFfiInit();

  late Directory directory;
  late String dbPath;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tawasul_backup');
    dbPath = path.join(directory.path, 'tawasul_pro.sqlite');
    final database = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: DatabaseSchema.create,
        onUpgrade: DatabaseSchema.upgrade,
      ),
    );
    await DatabaseSchema.prepareAndAdoptSprint3ACategories(database, createBackup: () async {});
    final batch = database.batch();
    for (var index = 0; index < 12; index++) {
      batch.insert('entities', <String, Object?>{
        'id': 'entity-$index',
        'entity_type': 'person',
        'display_name': 'شخص $index',
        'search_normalized': 'شخص $index',
        'trust_level': 'trusted',
        'is_archived': 0,
        'notes': 'بيانات $index',
        'created_at_utc': '2026-12-01T08:00:00.000Z',
        'updated_at_utc': '2026-12-01T08:00:00.000Z',
        'revision': 1,
      });
      batch.insert('entity_phones', <String, Object?>{
        'id': 'phone-$index',
        'entity_id': 'entity-$index',
        'label': 'mobile',
        'raw_number': '0777${index.toString().padLeft(7, '0')}',
        'normalized_e164': '+967777${index.toString().padLeft(7, '0')}',
        'is_primary': 1,
        'is_active': 1,
        'position': 0,
        'created_at_utc': '2026-12-01T08:00:00.000Z',
        'updated_at_utc': '2026-12-01T08:00:00.000Z',
      });
    }
    await batch.commit(noResult: true);
    await database.transaction<void>((transaction) async {
      await DatabaseSchema.ensureSprint3ARuleSchema(transaction);
      for (var index = 0; index < 5; index++) {
        await transaction.update(
          'entities',
          <String, Object?>{'trust_level': const <String>['very_trusted', 'trusted', 'unknown', 'suspicious', 'blocked'][index]},
          where: 'id = ?',
          whereArgs: <Object?>['entity-$index'],
        );
      }
      final category = (await transaction.query('tags', columns: <String>['id'], limit: 1)).single['id'] as String;
      await transaction.update('tags', <String, Object?>{
        'sort_order': 77,
        'updated_at_utc': '2026-12-01T08:00:00.000Z',
      }, where: 'id = ?', whereArgs: <Object?>[category]);
      await transaction.insert('entity_tags', <String, Object?>{
        'entity_id': 'entity-0', 'tag_id': category,
      });
      await transaction.insert('contact_trust_history', <String, Object?>{
        'id': 'trust-audit-proof', 'entity_id': 'entity-0', 'old_level': 'unknown',
        'new_level': 'trusted', 'changed_at': '2026-12-01T08:00:00.000Z',
        'reason': '', 'note': '', 'changed_by': 'test',
      });
      await transaction.insert('classification_history', <String, Object?>{
        'id': 'classification-audit-proof', 'entity_id': 'entity-0',
        'category_id': null, 'category_name_snapshot': 'اختبار',
        'action': 'assigned', 'source': 'manual', 'rule_id': null,
        'note': '', 'changed_at_utc': '2026-12-01T08:00:00.000Z',
      });
      await transaction.insert('classification_suggestion_dismissals', <String, Object?>{
        'id': 'dismissal-proof', 'entity_id': 'entity-0', 'rule_id': 'synthetic-rule',
        'target_category_id': 'synthetic-category', 'dismissed_at_utc': '2026-12-01T08:00:00.000Z',
      });
    });
    await database.close();
  });

  tearDown(() => directory.delete(recursive: true));

  test('verifyIntegrity reports both pragmas on the live database', () async {
    final database = await databaseFactoryFfi.openDatabase(dbPath);
    final service = EncryptedBackupService(
      sourcePath: dbPath,
      passphrase: _passphrase,
      openWithPassphrase: _hostOpener(),
    );
    final report = await service.verifyIntegrity(database);
    expect(report.integrityOk, isTrue);
    // Plain host SQLite has no SQLCipher pragma — the helper must tolerate
    // that instead of failing the backup.
    expect(report.cipherCheckAvailable, isFalse);
    expect(report.cipherOk, isTrue);
    expect(report.ok, isTrue);
    await database.close();
  });

  test('createSnapshot copies, verifies, and stays byte-identical in content',
      () async {
    final live = await databaseFactoryFfi.openDatabase(dbPath);
    await live.update(
      'entities',
      <String, Object?>{'merged_into_entity_id': 'entity-6'},
      where: "id = 'entity-7'",
    );
    final expectedTables = <String, List<Map<String, Object?>>>{
      for (final table in <String>[
        'entities', 'entity_phones', 'tags', 'entity_tags',
        'classification_history', 'classification_rules',
        'classification_suggestion_dismissals', 'contact_trust_history',
      ])
        table: await live.query(table, orderBy: table == 'entity_tags' ? 'entity_id, tag_id' : 'id'),
    };
    final service = EncryptedBackupService(
      sourcePath: dbPath,
      passphrase: _passphrase,
      openWithPassphrase: _hostOpener(),
    );
    final snapshotPath = path.join(directory.path, 'backup_snapshot.sqlite');
    final snapshot = await service.createSnapshot(
      destinationPath: snapshotPath,
      liveDatabase: live,
    );
    expect(snapshot.verified, isTrue);
    expect(snapshot.entityCount, 12);
    expect(snapshot.path, snapshotPath);
    expect(snapshot.byteLength, greaterThan(0));
    expect(snapshot.byteLength, await File(snapshotPath).length());
    expect(snapshot.createdAtUtc.isUtc, isTrue);
    await live.close();

    // Restore proof: the snapshot reopens as a full database with every
    // entity and phone row intact.
    final restored = await databaseFactoryFfi.openDatabase(snapshotPath);
    final integrity = await restored.rawQuery('PRAGMA integrity_check');
    expect(integrity.single.values.first, 'ok');
    final countRow = (await restored.rawQuery('SELECT COUNT(*) AS c FROM entities'))
        .single;
    expect(countRow['c'], 12);
    final sample = (await restored.query(
      'entities',
      columns: <String>['display_name', 'notes', 'merged_into_entity_id'],
      where: "id = 'entity-7'",
    ))
        .single;
    expect(sample['display_name'], 'شخص 7');
    expect(sample['notes'], 'بيانات 7');
    expect(sample['merged_into_entity_id'], 'entity-6');
    final visibleCount = (await restored.rawQuery(
      'SELECT COUNT(*) AS c FROM entities WHERE merged_into_entity_id IS NULL',
    )).single;
    expect(visibleCount['c'], 11);
    final phones = (await restored.rawQuery('SELECT COUNT(*) AS c FROM entity_phones'))
        .single;
    expect(phones['c'], 12);
    for (final entry in expectedTables.entries) {
      expect(
        await restored.query(entry.key, orderBy: entry.key == 'entity_tags' ? 'entity_id, tag_id' : 'id'),
        entry.value,
        reason: '${entry.key} rows must round-trip byte-for-byte at the SQL row level',
      );
    }
    expect(
      (await restored.query('entities', columns: <String>['trust_level'], where: 'id IN (?, ?, ?, ?, ?)', whereArgs: const <Object?>['entity-0', 'entity-1', 'entity-2', 'entity-3', 'entity-4'], orderBy: 'id'))
          .map((row) => row['trust_level']),
      <String>['very_trusted', 'trusted', 'unknown', 'suspicious', 'blocked'],
    );
    expect((await restored.rawQuery('PRAGMA integrity_check')).single.values.first, 'ok');
    // ignore: avoid_print
    print('SPRINT3A_BACKUP_RESTORE tables=${expectedTables.keys.join(',')} integrity=ok');
    // ignore: avoid_print
    print('SPRINT3A_TEST_PASS C8 encrypted backup/restore round-trip preserves Sprint 3A schema and row contents');
    await restored.close();

    // The service itself can open its own snapshot with the right key…
    expect(await service.canOpen(snapshotPath), isTrue);
    // …and rejects a wrong passphrase outright (fail closed).
    expect(
      await service.canOpen(snapshotPath, withPassphrase: 'wrong-passphrase'),
      isFalse,
    );
  });

  test('a service bound to a wrong passphrase refuses to back up', () async {
    final hostile = EncryptedBackupService(
      sourcePath: dbPath,
      passphrase: 'not-the-real-key',
      openWithPassphrase: _hostOpener(),
    );
    await expectLater(
      hostile.createSnapshot(
        destinationPath: path.join(directory.path, 'never.sqlite'),
      ),
      throwsA(isA<BackupPassphraseMismatchException>()),
    );
    expect(
      await hostile.canOpen(dbPath, withPassphrase: 'not-the-real-key'),
      isFalse,
      reason: 'even the declared key fails because it is not the real one',
    );
    expect(
      File(path.join(directory.path, 'never.sqlite')).existsSync(),
      isFalse,
      reason: 'a refused backup must not leave a partial file behind',
    );
  });

  test('a corrupted database file is rejected instead of snapshotted',
      () async {
    final corruptPath = path.join(directory.path, 'corrupt.sqlite');
    await File(corruptPath).writeAsBytes(
      List<int>.generate(4096, (index) => (index * 31) % 256),
      flush: true,
    );
    final service = EncryptedBackupService(
      sourcePath: corruptPath,
      passphrase: _passphrase,
      openWithPassphrase: _hostOpener(),
    );
    expect(await service.canOpen(corruptPath), isFalse);
    await expectLater(
      service.createSnapshot(
        destinationPath: path.join(directory.path, 'corrupt_backup.sqlite'),
      ),
      throwsA(isA<DatabaseException>()),
    );
  });
}
