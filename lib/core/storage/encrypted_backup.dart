import 'dart:io';

import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

/// Opens an encrypted SQLite file with a passphrase.
///
/// Production uses SQLCipher; host tests inject a factory that reproduces
/// SQLCipher's fail-closed behaviour (wrong passphrase ⇒ open/read throws)
/// because `sqflite_common_ffi` itself has no encryption layer.
typedef PassphraseDatabaseOpener = Future<sqlcipher.Database> Function(
  String databasePath,
  String passphrase,
);

/// Result of running `PRAGMA cipher_integrity_check` + `PRAGMA integrity_check`.
class BackupIntegrityReport {
  /// False when the host SQLite build does not implement the SQLCipher pragma
  /// (plain SQLite silently ignores unknown pragmas and returns no rows).
  final bool cipherCheckAvailable;
  final bool cipherOk;
  final bool integrityOk;
  final String message;

  const BackupIntegrityReport({
    required this.cipherCheckAvailable,
    required this.cipherOk,
    required this.integrityOk,
    required this.message,
  });

  bool get ok => cipherOk && integrityOk;
}

/// A verified copy of the encrypted database file.
class BackupSnapshot {
  final String path;
  final int byteLength;
  final int entityCount;
  final bool verified;
  final DateTime createdAtUtc;

  const BackupSnapshot({
    required this.path,
    required this.byteLength,
    required this.entityCount,
    required this.verified,
    required this.createdAtUtc,
  });
}

/// Thrown when a snapshot cannot be opened with the expected passphrase, or
/// when a deliberate wrong-key probe unexpectedly succeeds.
class BackupPassphraseMismatchException implements Exception {
  final String message;

  const BackupPassphraseMismatchException(this.message);

  @override
  String toString() => 'BackupPassphraseMismatchException: $message';
}

/// Creates and verifies encrypted database backup snapshots.
///
/// Flow: verify the live database (`cipher_integrity_check` +
/// `integrity_check`), checkpoint the WAL, copy the file to a temporary path,
/// atomically rename it into place, then reopen the copy with the passphrase
/// and prove it is a faithful, readable snapshot (integrity check + matching
/// entity count). The caller can additionally probe the copy with a wrong key
/// through [canOpen] to prove wrong-passphrase rejection.
class EncryptedBackupService {
  final String sourcePath;
  final String passphrase;
  final PassphraseDatabaseOpener openWithPassphrase;

  EncryptedBackupService({
    required this.sourcePath,
    required this.passphrase,
    PassphraseDatabaseOpener? openWithPassphrase,
  }) : openWithPassphrase = openWithPassphrase ?? _openSqlcipher;

  static Future<sqlcipher.Database> _openSqlcipher(
    String path,
    String passphrase,
  ) {
    return sqlcipher.openDatabase(
      path,
      password: passphrase,
      singleInstance: false,
    );
  }

  /// Runs both integrity pragmas against an open database.
  Future<BackupIntegrityReport> verifyIntegrity(
    sqlcipher.Database database,
  ) async {
    final cipherRows = await database.rawQuery('PRAGMA cipher_integrity_check');
    final cipherCheckAvailable = cipherRows.isNotEmpty;
    final cipherOk = !cipherCheckAvailable ||
        cipherRows.first.values.first == 'ok';
    final integrityRows = await database.rawQuery('PRAGMA integrity_check');
    final integrityOk =
        integrityRows.isNotEmpty && integrityRows.first.values.first == 'ok';
    return BackupIntegrityReport(
      cipherCheckAvailable: cipherCheckAvailable,
      cipherOk: cipherOk,
      integrityOk: integrityOk,
      message: integrityOk
          ? (cipherCheckAvailable ? 'ok' : 'integrity_check ok (no SQLCipher pragma)')
          : 'integrity_check failed',
    );
  }

  /// True when [pathToOpen] can be opened and read with [withPassphrase]
  /// (defaults to this service's key). A wrong key must fail safely and
  /// return false instead of surfacing a partial or plaintext database.
  Future<bool> canOpen(
    String pathToOpen, {
    String? withPassphrase,
  }) async {
    sqlcipher.Database? probe;
    try {
      probe = await openWithPassphrase(pathToOpen, withPassphrase ?? passphrase);
      // Reading forces SQLite/SQLCipher to decrypt at least one page, so a
      // wrong key cannot slip through a lazily-opened handle.
      final rows = await probe.rawQuery('PRAGMA integrity_check');
      return rows.isNotEmpty && rows.first.values.first == 'ok';
    } catch (_) {
      return false;
    } finally {
      if (probe != null) {
        await probe.close();
      }
    }
  }

  /// Creates a verified snapshot of the encrypted database at
  /// [destinationPath].
  ///
  /// Pass [liveDatabase] (the app's open handle) to checkpoint through it
  /// without opening a second connection to the same file. Without it the
  /// source is opened with the passphrase, checked, checkpointed, and closed
  /// before the copy starts.
  Future<BackupSnapshot> createSnapshot({
    required String destinationPath,
    sqlcipher.Database? liveDatabase,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw StateError('The database file does not exist: $sourcePath');
    }

    var entityCount = 0;
    final ownsConnection = liveDatabase == null;
    final database = liveDatabase ??
        await openWithPassphrase(sourcePath, passphrase);
    try {
      final report = await verifyIntegrity(database);
      if (!report.ok) {
        throw StateError(
          'Refusing to back up: ${report.message}.',
        );
      }
      entityCount = await _entityCount(database);
      // Fold the WAL into the main file so a plain file copy is consistent.
      // DELETE-journal databases answer with an error here; that is harmless.
      try {
        await database.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      } catch (_) {
        // Checkpoint is best-effort; the reopen verification below is the
        // actual correctness gate.
      }
    } finally {
      if (ownsConnection) {
        await database.close();
      }
    }

    final destination = File(destinationPath);
    await destination.parent.create(recursive: true);
    final temporary = File('$destinationPath.tmp');
    if (await temporary.exists()) {
      await temporary.delete();
    }
    if (await destination.exists()) {
      await destination.delete();
    }
    await source.copy(temporary.path);
    await temporary.rename(destinationPath);

    // Reopen the copy with the correct passphrase and prove it is a faithful
    // snapshot: integrity check must pass and the entity count must match.
    final restored = await openWithPassphrase(destinationPath, passphrase);
    try {
      final report = await verifyIntegrity(restored);
      if (!report.ok) {
        throw StateError('The backup snapshot failed ${report.message}.');
      }
      final restoredCount = await _entityCount(restored);
      if (restoredCount != entityCount) {
        throw StateError(
          'The backup snapshot holds $restoredCount entities, expected $entityCount.',
        );
      }
      final bytes = await destination.length();
      if (bytes <= 0) {
        throw StateError('The backup snapshot is empty.');
      }
      return BackupSnapshot(
        path: destinationPath,
        byteLength: bytes,
        entityCount: restoredCount,
        verified: true,
        createdAtUtc: DateTime.now().toUtc(),
      );
    } finally {
      await restored.close();
    }
  }

  Future<int> _entityCount(sqlcipher.Database database) async {
    final rows = await database.rawQuery('SELECT COUNT(*) AS c FROM entities');
    if (rows.isEmpty) {
      throw StateError('The entities table is missing from the snapshot.');
    }
    return (rows.first['c'] as int?) ?? 0;
  }
}
