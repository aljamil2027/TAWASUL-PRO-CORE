import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'key_material.dart';

/// The only component allowed to persist the database key.
///
/// On Android, the plugin stores the value using an Android Keystore-backed
/// encrypted preferences implementation. `resetOnError` is intentionally
/// false: silently deleting a key would make an existing database
/// unrecoverable without telling the user.
class DatabaseKeyStore {
  static const keyName = 'tawasul_pro.database_key.v1';

  static const _androidOptions = AndroidOptions(
    encryptedSharedPreferences: true,
    resetOnError: false,
  );

  final FlutterSecureStorage _storage;

  DatabaseKeyStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(aOptions: _androidOptions);

  /// Reads the existing key, or creates one only when the database is new.
  ///
  /// If the database exists but the key is unavailable, this fails closed
  /// instead of generating a new key and presenting an empty database.
  Future<String> loadOrCreate({required String databasePath}) async {
    final stored = await _storage.read(
      key: keyName,
      aOptions: _androidOptions,
    );

    if (stored != null) {
      KeyMaterial.decodeAndValidate(stored);
      return stored;
    }

    if (await File(databasePath).exists()) {
      throw const DatabaseKeyUnavailableException();
    }

    final created = KeyMaterial.generateEncoded();
    await _storage.write(
      key: keyName,
      value: created,
      aOptions: _androidOptions,
    );

    // Verify the write before opening the database. This catches a storage
    // backend that reports success but cannot read the value back.
    final persisted = await _storage.read(
      key: keyName,
      aOptions: _androidOptions,
    );
    if (persisted != created || !KeyMaterial.isValid(persisted ?? '')) {
      throw const DatabaseKeyUnavailableException();
    }
    return created;
  }
}

class DatabaseKeyUnavailableException implements Exception {
  const DatabaseKeyUnavailableException();

  @override
  String toString() =>
      'The database key is unavailable. Recovery is required; no replacement key was generated.';
}
