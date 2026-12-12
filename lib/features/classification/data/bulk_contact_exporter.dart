import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart';


/// Local, dependency-free CSV and vCard exporter. Queries and writes are
/// bounded to small ID chunks and never include archived or soft-merged rows.
class BulkContactExporter {
  final Database database;

  const BulkContactExporter(this.database);

  Future<File> exportCsv({required String directory, required String fileName, required Iterable<String> entityIds}) async {
    final output = File(path.join(directory, _safeFileName(fileName, 'csv')));
    await output.parent.create(recursive: true);
    final sink = output.openWrite();
    sink.write('\uFEFF');
    sink.writeln(_csvRow(const <String>['Name', 'Phone', 'Email', 'Categories', 'Notes']));
    try {
      await _forEachActive(entityIds, (entities) async {
        final phones = await _phoneMap(entities.map((row) => row['id'] as String));
        final tags = await _tagMap(entities.map((row) => row['id'] as String));
        for (final entity in entities) {
          final id = entity['id'] as String;
          final entityPhones = phones[id] ?? const <String>[];
          sink.writeln(_csvRow(<String>[
            entity['display_name'] as String? ?? '',
            entityPhones.join('; '),
            entity['email'] as String? ?? '',
            (tags[id] ?? const <String>[]).join('; '),
            entity['notes'] as String? ?? '',
          ]));
        }
      });
    } finally {
      await sink.flush();
      await sink.close();
    }
    return output;
  }

  Future<File> exportCsvChunks({required String directory, required String fileName, required Stream<List<String>> entityIdChunks}) async {
    final output = File(path.join(directory, _safeFileName(fileName, 'csv')));
    await output.parent.create(recursive: true);
    final sink = output.openWrite();
    sink.write('\uFEFF');
    sink.writeln(_csvRow(const <String>['Name', 'Phone', 'Email', 'Categories', 'Notes']));
    try {
      await _forEachActiveChunks(entityIdChunks, (entities) async {
        final phones = await _phoneMap(entities.map((row) => row['id'] as String));
        final tags = await _tagMap(entities.map((row) => row['id'] as String));
        for (final entity in entities) {
          final id = entity['id'] as String;
          sink.writeln(_csvRow(<String>[
            entity['display_name'] as String? ?? '',
            (phones[id] ?? const <String>[]).join('; '),
            entity['email'] as String? ?? '',
            (tags[id] ?? const <String>[]).join('; '),
            entity['notes'] as String? ?? '',
          ]));
        }
      });
    } finally {
      await sink.flush();
      await sink.close();
    }
    return output;
  }

  Future<File> exportVcf({required String directory, required String fileName, required Iterable<String> entityIds}) async {
    final output = File(path.join(directory, _safeFileName(fileName, 'vcf')));
    await output.parent.create(recursive: true);
    final sink = output.openWrite();
    try {
      await _forEachActive(entityIds, (entities) async {
        final phones = await _phoneMap(entities.map((row) => row['id'] as String));
        for (final entity in entities) {
          final id = entity['id'] as String;
          final name = entity['display_name'] as String? ?? '';
          sink.writeln('BEGIN:VCARD');
          sink.writeln('VERSION:3.0');
          sink.writeln('FN:${_escapeVcf(name)}');
          sink.writeln('N:${_escapeVcf(name)};;;;');
          final organization = entity['organization_name'] as String? ?? '';
          if (organization.isNotEmpty) sink.writeln('ORG:${_escapeVcf(organization)}');
          final email = entity['email'] as String? ?? '';
          if (email.isNotEmpty) sink.writeln('EMAIL;TYPE=INTERNET:${_escapeVcf(email)}');
          for (final phone in phones[id] ?? const <String>[]) {
            sink.writeln('TEL;TYPE=CELL:${_escapeVcf(phone)}');
          }
          sink.writeln('END:VCARD');
        }
      });
    } finally {
      await sink.flush();
      await sink.close();
    }
    return output;
  }

  Future<File> exportVcfChunks({required String directory, required String fileName, required Stream<List<String>> entityIdChunks}) async {
    final output = File(path.join(directory, _safeFileName(fileName, 'vcf')));
    await output.parent.create(recursive: true);
    final sink = output.openWrite();
    try {
      await _forEachActiveChunks(entityIdChunks, (entities) async {
        final phones = await _phoneMap(entities.map((row) => row['id'] as String));
        for (final entity in entities) {
          final id = entity['id'] as String;
          final name = entity['display_name'] as String? ?? '';
          sink.writeln('BEGIN:VCARD');
          sink.writeln('VERSION:3.0');
          sink.writeln('FN:${_escapeVcf(name)}');
          sink.writeln('N:${_escapeVcf(name)};;;;');
          final organization = entity['organization_name'] as String? ?? '';
          if (organization.isNotEmpty) sink.writeln('ORG:${_escapeVcf(organization)}');
          final email = entity['email'] as String? ?? '';
          if (email.isNotEmpty) sink.writeln('EMAIL;TYPE=INTERNET:${_escapeVcf(email)}');
          for (final phone in phones[id] ?? const <String>[]) {
            sink.writeln('TEL;TYPE=CELL:${_escapeVcf(phone)}');
          }
          sink.writeln('END:VCARD');
        }
      });
    } finally {
      await sink.flush();
      await sink.close();
    }
    return output;
  }

  Future<void> _forEachActive(
    Iterable<String> entityIds,
    Future<void> Function(List<Map<String, Object?>> rows) consume,
  ) => _forEachActiveChunks(_idChunks(entityIds), consume);

  Future<void> _forEachActiveChunks(
    Stream<List<String>> entityIdChunks,
    Future<void> Function(List<Map<String, Object?>> rows) consume,
  ) async {
    await for (final chunk in entityIdChunks) {
      if (chunk.isEmpty) continue;
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');
      final rows = await database.rawQuery('''
SELECT e.id, e.display_name, e.notes,
       COALESCE(p.email, '') AS email,
       COALESCE(p.organization_name, '') AS organization_name
FROM entities e LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE e.id IN ($placeholders) AND e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY e.id
''', chunk);
      await consume(rows);
    }
  }

  Stream<List<String>> _idChunks(Iterable<String> entityIds) async* {
    final ids = entityIds.toSet().toList(growable: false);
    for (var start = 0; start < ids.length; start += 400) {
      yield ids.skip(start).take(400).toList(growable: false);
    }
  }

  Future<Map<String, List<String>>> _phoneMap(Iterable<String> entityIds) async {
    final ids = entityIds.toList(growable: false);
    if (ids.isEmpty) return <String, List<String>>{};
    final placeholders = List<String>.filled(ids.length, '?').join(', ');
    final rows = await database.rawQuery('''
SELECT ep.entity_id, ep.raw_number FROM entity_phones ep
INNER JOIN entities e ON e.id = ep.entity_id
WHERE ep.entity_id IN ($placeholders) AND ep.is_active = 1
AND e.is_archived = 0 AND e.merged_into_entity_id IS NULL
ORDER BY ep.entity_id, ep.is_primary DESC, ep.position
''', ids);
    final result = <String, List<String>>{};
    for (final row in rows) {
      result.putIfAbsent(row['entity_id'] as String, () => <String>[])
          .add(row['raw_number'] as String? ?? '');
    }
    return result;
  }

  Future<Map<String, List<String>>> _tagMap(Iterable<String> entityIds) async {
    final ids = entityIds.toList(growable: false);
    if (ids.isEmpty) return <String, List<String>>{};
    final placeholders = List<String>.filled(ids.length, '?').join(', ');
    final rows = await database.rawQuery('''
SELECT et.entity_id, t.name FROM entity_tags et
INNER JOIN tags t ON t.id = et.tag_id
INNER JOIN entities e ON e.id = et.entity_id
WHERE et.entity_id IN ($placeholders) AND e.is_archived = 0
AND e.merged_into_entity_id IS NULL
ORDER BY et.entity_id, t.name COLLATE NOCASE
''', ids);
    final result = <String, List<String>>{};
    for (final row in rows) {
      result.putIfAbsent(row['entity_id'] as String, () => <String>[])
          .add(row['name'] as String? ?? '');
    }
    return result;
  }


  String _safeFileName(String requested, String extension) {
    var base = requested.trim();
    if (base.isEmpty) base = 'contacts';
    base = base.replaceAll(RegExp(r'[\\/:*?"<>|\u0000-\u001F]'), '_');
    if (base.toLowerCase().endsWith('.$extension')) return base;
    return '$base.$extension';
  }

  String _csvRow(List<String> values) => values.map((value) {
        final needsQuotes = value.contains(',') || value.contains('"') || value.contains('\r') || value.contains('\n');
        if (!needsQuotes) return value;
        return '"${value.replaceAll('"', '""')}"';
      }).join(',');

  String _escapeVcf(String value) => value
      .replaceAll('\\', '\\\\')
      .replaceAll(';', '\\;')
      .replaceAll(',', '\\,')
      .replaceAll('\r\n', '\\n')
      .replaceAll('\n', '\\n')
      .replaceAll('\r', '\\n');
}
