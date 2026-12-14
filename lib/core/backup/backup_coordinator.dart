import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import '../storage/encrypted_backup.dart';
import 'backup_candidate.dart';
import 'backup_passphrase.dart';
import 'backup_provider_refresh.dart';

/// The export callback must finish using the file before it returns. The
/// coordinator removes its private staging directory afterwards.
typedef BackupExporter = Future<void> Function(File file);

/// Changes the key of a staged database, never the active database.
typedef BackupRekey = Future<void> Function(
  String databasePath,
  String oldPassphrase,
  String newPassphrase,
);

class BackupOperationException implements Exception {
  final String message;

  const BackupOperationException(this.message);

  @override
  String toString() => message;
}

final Object _restoreReopenZoneKey = Object();

/// Recovery must not run inside the coordinator's verified reopen: its
/// rollback file is intentionally retained until reopening succeeds.
bool shouldRecoverInterruptedRestore(String dbPath) =>
    Zone.current[_restoreReopenZoneKey] != dbPath;

/// Recovers an interrupted first rename without discarding unverified data.
/// This must run before SQLite opens the active path.
Future<void> recoverInterruptedRestore(String dbPath) async {
  final active = File(dbPath);
  final backup = File('$dbPath.pre_restore.bak');
  if (await backup.exists()) {
    if (await active.exists()) {
      // The active file may not have been validated, and its WAL may contain
      // committed data. Keep both copies until a caller can resolve them.
      throw const BackupOperationException(
        'تعذّر إكمال الاستعادة السابقة. احتُفظ بالنسختين لحماية البيانات.',
      );
    }
    await backup.rename(dbPath);
  }
  final directory = active.parent;
  if (!await directory.exists()) return;
  final stagingPrefix = '${path.basename(dbPath)}.staging';
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is File && path.basename(entry.path).startsWith(stagingPrefix)) {
      await entry.delete();
    }
  }
}

/// Coordinates passphrase-protected backups and staged restores.
/// Callers must quiesce all database users throughout a restore.
class BackupCoordinator {
  final EncryptedBackupService service;
  final sqlcipher.Database Function() activeDatabase;
  final BackupExporter exportBackup;
  final BackupRekey? rekey;

  const BackupCoordinator({
    required this.service,
    required this.activeDatabase,
    required this.exportBackup,
    this.rekey,
  });

  Future<void> createEncryptedBackup({
    required String passphrase,
    required String confirmation,
  }) async {
    final validation = validateBackupPassphrase(passphrase, confirmation);
    if (validation != null) throw BackupOperationException(validation);

    Directory? staging;
    try {
      final parent = Directory(path.dirname(service.sourcePath));
      staging = await parent.createTemp('tawasul_backup_');
      final stagedPath = path.join(staging.path, 'backup.sqlite');
      await service.createSnapshot(
        destinationPath: stagedPath,
        liveDatabase: activeDatabase(),
      );
      await (rekey ?? _rekey)(stagedPath, service.passphrase, passphrase);
      final check = EncryptedBackupService(
        sourcePath: stagedPath,
        passphrase: passphrase,
        openWithPassphrase: service.openWithPassphrase,
      );
      if (!await check.canOpen(stagedPath) ||
          await check.canOpen(stagedPath, withPassphrase: '$passphrase-خطأ')) {
        throw const BackupOperationException('تعذّر التحقق من النسخة الاحتياطية.');
      }
      await exportBackup(File(stagedPath));
    } on BackupOperationException {
      rethrow;
    } catch (_) {
      throw const BackupOperationException('تعذّر إنشاء النسخة الاحتياطية أو حفظها.');
    } finally {
      if (staging != null) {
        try {
          await staging.delete(recursive: true);
        } catch (_) {
          // Cleanup is best effort; the staged file remains encrypted.
        }
      }
    }
  }

  /// Validates and rekeys a private candidate before closing the active store.
  /// The lifecycle callbacks must leave no other live connections or writers.
  Future<void> restoreEncryptedBackup({
    required File selectedFile,
    required String passphrase,
    required Future<void> Function() closeActiveDatabase,
    required Future<void> Function() reopenActiveDatabase,
    required ProviderContainer container,
  }) async {
    final dbPath = service.sourcePath;
    final active = File(dbPath);
    final staging = File('$dbPath.staging');
    final previous = File('$dbPath.pre_restore.bak');
    VerifiedBackupCandidate? candidate;
    var closed = false;
    var movedPrevious = false;
    var installed = false;
    var ownsStaging = false;
    try {
      if (await previous.exists() || await staging.exists()) {
        throw const BackupOperationException(
          'توجد استعادة سابقة تحتاج إلى المعالجة قبل المتابعة.',
        );
      }
      candidate = await BackupCandidateVerifier(
        stagingDirectory: active.parent,
        openWithPassphrase: service.openWithPassphrase,
      ).verify(selectedFile: selectedFile, passphrase: passphrase);
      ownsStaging = true;
      await File(candidate.path).copy(staging.path);
      await (rekey ?? _rekey)(staging.path, passphrase, service.passphrase);
      if (!await service.canOpen(staging.path)) {
        throw const BackupOperationException('تعذّر التحقق من النسخة المستعادة.');
      }
      // Never delete an uncheckpointed WAL: its committed changes belong to
      // the previous database and must survive a rollback.
      final checkpoint = await activeDatabase().rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      if (checkpoint.isNotEmpty && checkpoint.first['busy'] != 0) {
        throw const BackupOperationException('تعذّر إيقاف الكتابة على قاعدة البيانات.');
      }
      await closeActiveDatabase();
      closed = true;
      await active.rename(previous.path);
      movedPrevious = true;
      for (final suffix in <String>['-wal', '-shm']) {
        final sidecar = File('$dbPath$suffix');
        if (await sidecar.exists()) await sidecar.delete();
      }
      await staging.rename(dbPath);
      installed = true;
      await runZoned(
        reopenActiveDatabase,
        zoneValues: <Object, Object>{_restoreReopenZoneKey: dbPath},
      );
      closed = false;
      await previous.delete();
      movedPrevious = false;
      refreshProvidersAfterRestore(container);
    } on InvalidBackupCandidate {
      throw const BackupOperationException(InvalidBackupCandidate.message);
    } catch (_) {
      if (movedPrevious) {
        try {
          await closeActiveDatabase();
          if (installed && await active.exists()) await active.delete();
          for (final suffix in <String>['-wal', '-shm']) {
            final sidecar = File('$dbPath$suffix');
            if (await sidecar.exists()) await sidecar.delete();
          }
          await previous.rename(dbPath);
          await reopenActiveDatabase();
        } catch (_) {
          // Preserve the pre-restore file for recovery if rollback cannot finish.
        }
      } else if (closed) {
        try {
          await reopenActiveDatabase();
        } catch (_) {}
      }
      throw const BackupOperationException('تعذّر إكمال الاستعادة.');
    } finally {
      if (candidate != null) {
        try {
          await candidate.dispose();
        } catch (_) {}
      }
      if (ownsStaging && await staging.exists()) {
        try {
          await staging.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _rekey(String databasePath, String oldKey, String newKey) async {
    final database = await service.openWithPassphrase(databasePath, oldKey);
    try {
      final escaped = newKey.replaceAll("'", "''");
      await database.rawQuery("PRAGMA rekey = '$escaped'");
    } finally {
      await database.close();
    }
  }
}
