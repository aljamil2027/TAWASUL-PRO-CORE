import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import '../storage/database_schema.dart';
import '../storage/encrypted_backup.dart';

/// A private copy of a selected backup, verified before any restore begins.
/// The owner must dispose it when the restore operation has finished.
class VerifiedBackupCandidate {
  final Directory _directory;
  final String path;

  VerifiedBackupCandidate._(this._directory, this.path);

  Future<void> dispose() async {
    if (await _directory.exists()) {
      await _directory.delete(recursive: true);
    }
  }
}

/// A deliberately generic message: SQLCipher cannot reliably distinguish a
/// wrong key from a damaged encrypted file.
class InvalidBackupCandidate implements Exception {
  static const message =
      'تعذّر فتح النسخة الاحتياطية. كلمة المرور غير صحيحة أو الملف تالف أو غير صالح.';

  @override
  String toString() => message;
}

/// Copies and verifies an untrusted selection without opening the active DB.
class BackupCandidateVerifier {
  final Directory stagingDirectory;
  final PassphraseDatabaseOpener? openWithPassphrase;

  const BackupCandidateVerifier({
    required this.stagingDirectory,
    this.openWithPassphrase,
  });

  Future<VerifiedBackupCandidate> verify({
    required File selectedFile,
    required String passphrase,
  }) async {
    Directory? temporary;
    sqlcipher.Database? database;
    try {
      if (!await selectedFile.exists() || await selectedFile.length() == 0) {
        throw InvalidBackupCandidate();
      }
      await stagingDirectory.create(recursive: true);
      temporary = await stagingDirectory.createTemp('backup_candidate_');
      final copyPath = path.join(temporary.path, 'candidate.sqlite');
      await selectedFile.copy(copyPath);
      final service = EncryptedBackupService(
        sourcePath: copyPath,
        passphrase: passphrase,
        openWithPassphrase: openWithPassphrase,
      );
      database = await service.openWithPassphrase(copyPath, passphrase);
      final integrity = await service.verifyIntegrity(database);
      if (!integrity.ok) throw InvalidBackupCandidate();
      final versionRows = await database.rawQuery('PRAGMA user_version');
      final version = versionRows.single.values.single as int;
      if (version < 1 || version > DatabaseSchema.version) {
        throw InvalidBackupCandidate();
      }
      await database.rawQuery('SELECT COUNT(*) FROM entities');
      await database.close();
      database = null;
      return VerifiedBackupCandidate._(temporary, copyPath);
    } catch (_) {
      if (database != null) {
        try {
          await database.close();
        } catch (_) {}
      }
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } catch (_) {}
      }
      throw InvalidBackupCandidate();
    }
  }
}
