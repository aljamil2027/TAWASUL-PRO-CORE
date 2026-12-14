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

/// Whether a verified restore is waiting for the next startup.
Future<bool> hasPendingRestore(String dbPath) =>
    File('$dbPath.pending_restore').exists();

/// Cancels a staged restore without touching the active database.
Future<void> cancelPendingRestore(String dbPath) async {
  final pending = File('$dbPath.pending_restore');
  if (await pending.exists()) await pending.delete();
}

/// Applies a staged restore at startup, before publishing any DB handle.
/// Checkpoint the original first so its WAL contents survive rollback.
Future<void> applyPendingRestore(
  String dbPath, {
  required String deviceKey,
  PassphraseDatabaseOpener? openWithPassphrase,
}) async {
  final active = File(dbPath);
  final pending = File('$dbPath.pending_restore');
  final previous = File('$dbPath.pre_restore.bak');
  if (!await pending.exists()) return;
  if (await previous.exists()) {
    throw const BackupOperationException('توجد استعادة سابقة تحتاج إلى المعالجة.');
  }
  final service = EncryptedBackupService(
    sourcePath: dbPath,
    passphrase: deviceKey,
    openWithPassphrase: openWithPassphrase,
  );
  var movedPrevious = false;
  var installed = false;
  try {
    if (await active.exists()) {
      final old = await service.openWithPassphrase(dbPath, deviceKey);
      try {
        final rows = await old.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
        if (rows.isNotEmpty && rows.first['busy'] != 0) {
          throw const BackupOperationException('تعذّر إيقاف الكتابة على قاعدة البيانات.');
        }
      } finally {
        await old.close();
      }
      await active.rename(previous.path);
      movedPrevious = true;
    }
    for (final suffix in <String>['-wal', '-shm']) {
      final sidecar = File('$dbPath$suffix');
      if (await sidecar.exists()) await sidecar.delete();
    }
    await pending.rename(dbPath);
    installed = true;
    if (!await service.canOpen(dbPath)) {
      throw const BackupOperationException('تعذّر التحقق من النسخة المستعادة.');
    }
    if (movedPrevious) await previous.delete();
  } catch (_) {
    if (installed && await active.exists()) await active.delete();
    for (final suffix in <String>['-wal', '-shm']) {
      final sidecar = File('$dbPath$suffix');
      if (await sidecar.exists() && movedPrevious) await sidecar.delete();
    }
    if (movedPrevious && await previous.exists()) {
      await previous.rename(dbPath);
      // The original database remains usable; startup can proceed with it.
      return;
    }
    throw const BackupOperationException('تعذّر تطبيق النسخة المستعادة.');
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

  /// Prepares a device-key-encrypted restore without touching the live store.
  Future<void> stageEncryptedRestore({
    required File selectedFile,
    required String passphrase,
  }) async {
    final dbPath = service.sourcePath;
    final pending = File('$dbPath.pending_restore');
    final temporary = File('$dbPath.pending_restore.tmp');
    VerifiedBackupCandidate? candidate;
    var ownsTemporary = false;
    try {
      if (await pending.exists()) {
        throw const BackupOperationException('توجد نسخة استعادة بانتظار التطبيق.');
      }
      candidate = await BackupCandidateVerifier(
        stagingDirectory: pending.parent,
        openWithPassphrase: service.openWithPassphrase,
      ).verify(selectedFile: selectedFile, passphrase: passphrase);
      await temporary.create(exclusive: true);
      ownsTemporary = true;
      await File(candidate.path).copy(temporary.path);
      await (rekey ?? _rekey)(temporary.path, passphrase, service.passphrase);
      if (!await service.canOpen(temporary.path)) {
        throw const BackupOperationException('تعذّر التحقق من النسخة المستعادة.');
      }
      if (await pending.exists()) {
        throw const BackupOperationException('توجد نسخة استعادة بانتظار التطبيق.');
      }
      await temporary.rename(pending.path);
      ownsTemporary = false;
    } on InvalidBackupCandidate {
      throw const BackupOperationException(InvalidBackupCandidate.message);
    } on BackupOperationException {
      rethrow;
    } catch (_) {
      throw const BackupOperationException('تعذّر تجهيز النسخة المستعادة.');
    } finally {
      if (candidate != null) {
        try {
          await candidate.dispose();
        } catch (_) {}
      }
      if (ownsTemporary && await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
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
