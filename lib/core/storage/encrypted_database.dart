import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import '../security/key_manager.dart';
import '../startup/startup_failure.dart';
import 'database_schema.dart';
import 'encrypted_backup.dart';

typedef DatabasesPathLoader = Future<String> Function();
typedef RestoreMarkersHook = Future<void> Function(String databasePath);
typedef PendingRestoreHook = Future<void> Function(
  String databasePath,
  String key,
);
typedef EncryptedDatabaseOpener = Future<sqlcipher.Database> Function(
  String databasePath, {
  required String password,
  required int version,
  required Future<void> Function(sqlcipher.Database database) onConfigure,
  required Future<void> Function(sqlcipher.Database database, int version)
      onCreate,
  required Future<void> Function(
    sqlcipher.Database database,
    int oldVersion,
    int newVersion,
  ) onUpgrade,
});
typedef DatabaseSchemaInitializer = Future<bool> Function(
  sqlcipher.Database database,
);

/// Offline-first SQLCipher store used by the app and Android proof.
class EncryptedDatabase {
  static const fileName = 'tawasul_pro.sqlite';

  final DatabaseKeyStore _keyStore;
  final DatabasesPathLoader _getDatabasesPath;
  final RestoreMarkersHook? _checkRestoreMarkers;
  final PendingRestoreHook? _applyPendingRestore;
  final EncryptedDatabaseOpener _openDatabase;
  final DatabaseSchemaInitializer? _initializeSchema;
  sqlcipher.Database? _database;
  String? _databasePath;
  bool _fts5Supported = false;

  EncryptedDatabase({
    DatabaseKeyStore? keyStore,
    DatabasesPathLoader? getDatabasesPath,
    RestoreMarkersHook? checkRestoreMarkers,
    PendingRestoreHook? applyPendingRestore,
    EncryptedDatabaseOpener? openDatabase,
    DatabaseSchemaInitializer? initializeSchema,
  })  : _keyStore = keyStore ?? DatabaseKeyStore(),
        _getDatabasesPath = getDatabasesPath ?? sqlcipher.getDatabasesPath,
        _checkRestoreMarkers = checkRestoreMarkers,
        _applyPendingRestore = applyPendingRestore,
        _openDatabase = openDatabase ?? _defaultOpenDatabase,
        _initializeSchema = initializeSchema;

  static Future<sqlcipher.Database> _defaultOpenDatabase(
    String databasePath, {
    required String password,
    required int version,
    required Future<void> Function(sqlcipher.Database database) onConfigure,
    required Future<void> Function(sqlcipher.Database database, int version)
        onCreate,
    required Future<void> Function(
      sqlcipher.Database database,
      int oldVersion,
      int newVersion,
    ) onUpgrade,
  }) {
    return sqlcipher.openDatabase(
      databasePath,
      password: password,
      version: version,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
    );
  }

  bool get isOpen => _database != null;

  sqlcipher.Database get database {
    final value = _database;
    if (value == null) {
      throw StateError('The encrypted database is not open.');
    }
    return value;
  }

  String get databasePath {
    final value = _databasePath;
    if (value == null) {
      throw StateError('The encrypted database is not open.');
    }
    return value;
  }

  bool get fts5Supported => _fts5Supported;

  Future<String> open() async {
    if (_database != null) {
      return databasePath;
    }

    final filePath = await runStartupStage<String>(
      StartupStage.dbPath,
      () async {
        final directory = await _getDatabasesPath();
        return path.join(directory, fileName);
      },
    );

    final checkRestoreMarkers = _checkRestoreMarkers;
    if (checkRestoreMarkers != null) {
      await runStartupStage<void>(
        StartupStage.restoreMarkers,
        () => checkRestoreMarkers(filePath),
      );
    }

    final key = await runStartupStage<String>(
      StartupStage.key,
      () => _keyStore.loadOrCreate(databasePath: filePath),
    );

    final applyPendingRestore = _applyPendingRestore;
    if (applyPendingRestore != null) {
      await runStartupStage<void>(
        StartupStage.pendingRestore,
        () => applyPendingRestore(filePath, key),
      );
    }

    try {
      final opened = await runStartupStage<sqlcipher.Database>(
        StartupStage.open,
        () => _openDatabase(
          filePath,
          password: key,
          version: DatabaseSchema.version,
          onConfigure: (database) async {
            await database.execute('PRAGMA foreign_keys = ON');
          },
          onCreate: DatabaseSchema.create,
          onUpgrade: DatabaseSchema.upgrade,
        ),
      );
      _database = opened;
      _databasePath = filePath;

      final initializeSchema = _initializeSchema ?? _defaultInitializeSchema;
      _fts5Supported = await runStartupStage<bool>(
        StartupStage.schema,
        () => initializeSchema(opened),
      );
      return filePath;
    } catch (_) {
      try {
        await close();
      } catch (_) {
        // Preserve the original startup failure if closing also fails.
      }
      rethrow;
    }
  }

  Future<bool> _defaultInitializeSchema(sqlcipher.Database database) async {
    await DatabaseSchema.ensureImportSchema(database);
    await DatabaseSchema.ensureWorkflowSchema(database);
    // Sprint 1 upgrade: run inside one transaction so the trust CHECK
    // rewrite, the schema reload, and the legacy value remap commit together
    // on every open (fresh, migrated, or shipped v0.3.1 databases).
    await database.transaction<void>((transaction) async {
      await DatabaseSchema.ensureContactIntelligenceSchema(transaction);
      await DatabaseSchema.ensureSoftMergeSchema(transaction);
    });
    await _ensureSprint3ACategoriesPostOpen();
    return DatabaseSchema.ensureSearchSchema(database);
  }

  Future<void> _ensureSprint3ACategoriesPostOpen() async {
    await DatabaseSchema.prepareAndAdoptSprint3ACategories(
      database,
      createBackup: () async {
        final snapshot = await createBackupSnapshot(destinationPath: defaultBackupPath());
        if (!snapshot.verified) {
          throw StateError('The pre-seed encrypted backup did not verify.');
        }
      },
    );
    await database.transaction<void>((transaction) async {
      await DatabaseSchema.ensureSprint3ARuleSchema(transaction);
    });
  }

  /// Builds the backup helper bound to this database's stored key.
  Future<EncryptedBackupService> backupService() async {
    final key = await _keyStore.loadOrCreate(databasePath: databasePath);
    return EncryptedBackupService(sourcePath: databasePath, passphrase: key);
  }

  /// Verifies SQLCipher + SQLite integrity of the live database.
  Future<BackupIntegrityReport> verifyIntegrity() async {
    final service = await backupService();
    return service.verifyIntegrity(database);
  }

  /// Creates a verified encrypted snapshot of this database.
  Future<BackupSnapshot> createBackupSnapshot({
    required String destinationPath,
  }) async {
    final service = await backupService();
    return service.createSnapshot(
      destinationPath: destinationPath,
      liveDatabase: database,
    );
  }

  /// Default timestamped snapshot path next to the live database file.
  String defaultBackupPath() {
    final now = DateTime.now().toUtc();
    final stamp =
        '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    return path.join(path.dirname(databasePath), 'tawasul_pro_backup_$stamp.sqlite');
  }

  Future<void> writeProbe({String value = 'sprint-0-ok'}) async {
    await database.insert(
      'system_probe',
      <String, Object?>{
        'id': 1,
        'value': value,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: sqlcipher.ConflictAlgorithm.replace,
    );
  }

  Future<String?> readProbe() async {
    final rows = await database.query(
      'system_probe',
      columns: <String>['value'],
      where: 'id = ?',
      whereArgs: <Object?>[1],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  /// Smoke signal: the first 16 bytes do not expose SQLite's plaintext header.
  /// This is not a substitute for an independent cryptographic audit.
  Future<bool> hasEncryptedFileHeader() async {
    final bytes = await File(databasePath)
        .openRead(0, 16)
        .fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
    final header = utf8.decode(bytes, allowMalformed: true);
    return !header.startsWith('SQLite format 3');
  }

  Future<void> close() async {
    final database = _database;
    _database = null;
    _databasePath = null;
    _fts5Supported = false;
    if (database != null) {
      await database.close();
    }
  }
}
