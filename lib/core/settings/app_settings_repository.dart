import 'package:sqflite_sqlcipher/sqflite.dart';

class AppSettingsRepository {
  final Database database;

  const AppSettingsRepository(this.database);

  Future<String> defaultCountryCode() async {
    final rows = await database.query(
      'app_settings',
      columns: <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>['default_country_code'],
      limit: 1,
    );
    return rows.isEmpty ? '+967' : rows.single['value'] as String;
  }

  Future<void> setDefaultCountryCode(String value) async {
    final digits = value.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) {
      throw const FormatException('A country code must contain digits.');
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await database.insert(
      'app_settings',
      <String, Object?>{
        'key': 'default_country_code',
        'value': '+$digits',
        'updated_at_utc': now,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
