import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import '../security/key_manager.dart';
import 'database_schema.dart';

/// Offline-first SQLCipher store used by the app and Android proof.
class EncryptedDatabase {
  static const fileName = 'tawasul_pro.sqlite';

  final DatabaseKeyStore _keyStore;
  sqlcipher.Database? _database;
  String? _databasePath;
  bool _fts5Supported = false;

  EncryptedDatabase({DatabaseKeyStore? keyStore})
      : _keyStore = keyStore ?? DatabaseKeyStore();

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

    final directory = await sqlcipher.getDatabasesPath();
    final filePath = path.join(directory, fileName);
    final key = await _keyStore.loadOrCreate(databasePath: filePath);

    _database = await sqlcipher.openDatabase(
      filePath,
      password: key,
      version: DatabaseSchema.version,
      onConfigure: (database) async {
        await database.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: DatabaseSchema.create,
      onUpgrade: DatabaseSchema.upgrade,
    );
    _databasePath = filePath;
    await DatabaseSchema.ensureImportSchema(database);
    await DatabaseSchema.ensureWorkflowSchema(database);
    _fts5Supported = await DatabaseSchema.ensureSearchSchema(database);
    return filePath;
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
