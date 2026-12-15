import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/backup/backup_candidate.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/storage/encrypted_backup.dart';

void main() {
  sqfliteFfiInit();

  test('rejects wrong passphrases and damaged files without changing live data',
      () async {
    final directory = await Directory.systemTemp.createTemp('backup_candidate_test_');
    addTearDown(() => directory.delete(recursive: true));
    final livePath = path.join(directory.path, 'live.sqlite');
    final live = await databaseFactoryFfi.openDatabase(
      livePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchema.version,
        onCreate: DatabaseSchema.create,
      ),
    );
    addTearDown(live.close);
    await live.insert('entities', <String, Object?>{
      'id': 'contact-1',
      'entity_type': 'person',
      'display_name': 'شخص',
      'search_normalized': 'شخص',
      'trust_level': 'unknown',
      'is_archived': 0,
      'created_at_utc': '2026-01-01',
      'updated_at_utc': '2026-01-01',
    });
    final backup = path.join(directory.path, 'backup.sqlite');
    Future<Database> opener(String databasePath, String passphrase) async {
      if (passphrase != 'correct-passphrase') {
        throw const BackupPassphraseMismatchException('wrong passphrase');
      }
      return databaseFactoryFfi.openDatabase(databasePath);
    }
    final service = EncryptedBackupService(
      sourcePath: livePath,
      passphrase: 'correct-passphrase',
      openWithPassphrase: opener,
    );
    await service.createSnapshot(destinationPath: backup, liveDatabase: live);
    final verifier = BackupCandidateVerifier(
      stagingDirectory: directory,
      openWithPassphrase: opener,
    );
    await expectLater(
      verifier.verify(selectedFile: File(backup), passphrase: 'wrong'),
      throwsA(isA<InvalidBackupCandidate>()),
    );
    final damaged = File(path.join(directory.path, 'damaged.sqlite'));
    await damaged.writeAsBytes(List<int>.filled(4096, 0));
    await expectLater(
      verifier.verify(selectedFile: damaged, passphrase: 'correct-passphrase'),
      throwsA(isA<InvalidBackupCandidate>()),
    );
    expect((await live.rawQuery('SELECT COUNT(*) AS c FROM entities')).single['c'], 1);
    final candidate = await verifier.verify(
      selectedFile: File(backup),
      passphrase: 'correct-passphrase',
    );
    expect(await File(candidate.path).exists(), isTrue);
    await candidate.dispose();
    expect(await File(candidate.path).exists(), isFalse);
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_candidate_verification');
  });
}
