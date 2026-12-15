import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/backup/backup_coordinator.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/storage/encrypted_backup.dart';

void main() {
  sqfliteFfiInit();
  test('recovers the previous file when an interrupted swap left it missing',
      () async {
    final directory = await Directory.systemTemp.createTemp('restore_recovery_');
    addTearDown(() => directory.delete(recursive: true));
    final dbPath = path.join(directory.path, 'database.sqlite');
    await File('$dbPath.pre_restore.bak').writeAsString('previous');
    await File('$dbPath.staging').writeAsString('staged');
    await recoverInterruptedRestore(dbPath);
    expect(await File(dbPath).readAsString(), 'previous');
    expect(await File('$dbPath.pre_restore.bak').exists(), isFalse);
    expect(await File('$dbPath.staging').exists(), isFalse);
  });

  test('preserves both files when the swap state is ambiguous', () async {
    final directory = await Directory.systemTemp.createTemp('restore_recovery_');
    addTearDown(() => directory.delete(recursive: true));
    final dbPath = path.join(directory.path, 'database.sqlite');
    await File(dbPath).writeAsString('restored');
    await File('$dbPath.pre_restore.bak').writeAsString('previous');
    await File('$dbPath-wal').writeAsString('journal');
    await expectLater(
      recoverInterruptedRestore(dbPath),
      throwsA(isA<BackupOperationException>()),
    );
    expect(await File(dbPath).readAsString(), 'restored');
    expect(await File('$dbPath.pre_restore.bak').readAsString(), 'previous');
    expect(await File('$dbPath-wal').readAsString(), 'journal');
  });

  test('round trip preserves 4280 contacts and refreshes providers', () async {
    final directory = await Directory.systemTemp.createTemp('backup_roundtrip_');
    addTearDown(() => directory.delete(recursive: true));
    final dbPath = path.join(directory.path, 'database.sqlite');
    final exported = File(path.join(directory.path, 'export.sqlite'));
    var live = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onCreate: DatabaseSchema.create,
      ),
    );
    await live.execute('PRAGMA application_id = 101');
    addTearDown(() async {
      if (live.isOpen) await live.close();
    });
    final batch = live.batch();
    for (var index = 0; index < 4280; index++) {
      batch.insert('entities', <String, Object?>{
        'id': 'entity-$index',
        'entity_type': 'person',
        'display_name': 'شخص $index',
        'search_normalized': 'شخص $index',
        'trust_level': 'unknown',
        'is_archived': 0,
        'created_at_utc': '2026-01-01',
        'updated_at_utc': '2026-01-01',
      });
    }
    await batch.commit(noResult: true);

    int keyCode(String key) => switch (key) {
      'device-key' => 101,
      'backup-password' => 202,
      _ => 303,
    };
    Future<Database> opener(String filePath, String key) async {
      final db = await databaseFactoryFfi.openDatabase(
        filePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        final rows = await db.rawQuery('PRAGMA application_id');
        if (rows.single.values.single != keyCode(key)) {
          throw const BackupPassphraseMismatchException('wrong key');
        }
        return db;
      } catch (_) {
        await db.close();
        rethrow;
      }
    }
    Future<void> rekey(String filePath, String oldKey, String newKey) async {
      final db = await opener(filePath, oldKey);
      await db.execute('PRAGMA application_id = ${keyCode(newKey)}');
      await db.close();
    }
    var refreshes = 0;
    final container = ProviderContainer(overrides: [
      dashboardContactCountProvider.overrideWith((ref) async {
        refreshes++;
        return (await live.rawQuery('SELECT COUNT(*) AS c FROM entities'))
            .single['c'] as int;
      }),
    ]);
    addTearDown(container.dispose);
    final subscription = container.listen(dashboardContactCountProvider, (_, _) {});
    addTearDown(subscription.close);
    expect(await container.read(dashboardContactCountProvider.future), 4280);
    final service = EncryptedBackupService(
      sourcePath: dbPath,
      passphrase: 'device-key',
      openWithPassphrase: opener,
    );
    final coordinator = BackupCoordinator(
      service: service,
      activeDatabase: () => live,
      exportBackup: (file) async { await file.copy(exported.path); },
      rekey: rekey,
    );
    await coordinator.createEncryptedBackup(
      passphrase: 'backup-password', confirmation: 'backup-password',
    );
    await live.delete('entities');
    Future<void> close() async {
      if (live.isOpen) await live.close();
    }
    Future<void> reopen() async {
      if (shouldRecoverInterruptedRestore(dbPath)) {
        await recoverInterruptedRestore(dbPath);
      }
      live = await opener(dbPath, 'device-key');
    }
    final damaged = File(path.join(directory.path, 'damaged.sqlite'));
    await damaged.writeAsBytes(List<int>.filled(4096, 0));
    for (final selection in <File>[exported, damaged]) {
      await expectLater(
        coordinator.restoreEncryptedBackup(
          selectedFile: selection,
          passphrase: selection == exported ? 'wrong-password' : 'backup-password',
          closeActiveDatabase: close,
          reopenActiveDatabase: reopen,
          container: container,
        ),
        throwsA(isA<BackupOperationException>()),
      );
    }
    expect((await live.rawQuery('SELECT COUNT(*) AS c FROM entities')).single['c'], 0);
    expect(refreshes, 1);
    await coordinator.restoreEncryptedBackup(
      selectedFile: exported,
      passphrase: 'backup-password',
      closeActiveDatabase: close,
      reopenActiveDatabase: reopen,
      container: container,
    );
    expect(await container.read(dashboardContactCountProvider.future), 4280);
    expect(refreshes, 2);
    expect(await File('$dbPath.pre_restore.bak').exists(), isFalse);
    expect(await File('$dbPath.staging').exists(), isFalse);
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_controller_roundtrip');

    for (final selection in <File>[exported, damaged]) {
      await expectLater(
        coordinator.stageEncryptedRestore(
          selectedFile: selection,
          passphrase: selection == exported ? 'wrong-password' : 'backup-password',
        ),
        throwsA(isA<BackupOperationException>()),
      );
      expect(await hasPendingRestore(dbPath), isFalse);
      expect((await live.rawQuery('SELECT COUNT(*) AS c FROM entities')).single['c'], 4280);
    }
    await coordinator.stageEncryptedRestore(
      selectedFile: exported, passphrase: 'backup-password',
    );
    expect(await hasPendingRestore(dbPath), isTrue);
    await cancelPendingRestore(dbPath);
    expect(await hasPendingRestore(dbPath), isFalse);
    await coordinator.stageEncryptedRestore(
      selectedFile: exported, passphrase: 'backup-password',
    );
    await live.delete('entities');
    expect((await live.rawQuery('SELECT COUNT(*) AS c FROM entities')).single['c'], 0);
    await live.close();
    await recoverInterruptedRestore(dbPath);
    await applyPendingRestore(dbPath, deviceKey: 'device-key', openWithPassphrase: opener);
    live = await opener(dbPath, 'device-key');
    expect((await live.rawQuery('SELECT COUNT(*) AS c FROM entities')).single['c'], 4280);
    expect(await hasPendingRestore(dbPath), isFalse);
    expect(await File('$dbPath.pre_restore.bak').exists(), isFalse);

    await live.delete('entities', where: 'id = ?', whereArgs: <Object?>['entity-0']);
    await live.close();
    await File('$dbPath.pending_restore').writeAsBytes(List<int>.filled(4096, 0));
    await applyPendingRestore(dbPath, deviceKey: 'device-key', openWithPassphrase: opener);
    live = await opener(dbPath, 'device-key');
    expect((await live.rawQuery('SELECT COUNT(*) AS c FROM entities')).single['c'], 4279);
    expect(await File('$dbPath.pre_restore.bak').exists(), isFalse);
    expect(await hasPendingRestore(dbPath), isFalse);
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_staged_startup_restore');
  });

}
