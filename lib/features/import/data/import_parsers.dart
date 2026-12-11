import 'dart:convert';
import 'dart:isolate';

import 'package:archive/archive.dart';

import '../../../core/identity/uuid_value.dart';
import '../../../core/phone/phone_number_normalizer.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../domain/import_models.dart';

/// Pure-Dart parsers for the supported offline sources. No parser opens the
/// database or performs network I/O, which makes the same code usable inside
/// the analysis isolate and in deterministic unit tests.
class ImportParsers {
  const ImportParsers._();

  static ImportPhoneValue phoneValue(
    String raw, {
    String label = 'mobile',
    String defaultCountryCode = '+967',
  }) {
    final value = raw.trim();
    final isServiceCode = _isServiceCode(value);
    final normalized = isServiceCode
        ? ''
        : normalizePhoneNumber(
            value,
            defaultCountryCode: defaultCountryCode,
          );
    final incompleteReason = isServiceCode ? null : _incompleteReason(value, normalized);
    return ImportPhoneValue(
      rawNumber: value,
      label: label,
      normalizedE164: normalized,
      isIncomplete: incompleteReason != null,
      isServiceCode: isServiceCode,
      incompleteReason: incompleteReason,
    );
  }

  static List<ImportContactRow> parseVcf(
    String input, {
    String defaultCountryCode = '+967',
  }) {
    final rows = <ImportContactRow>[];
    final cards = <List<String>>[];
    var current = <String>[];
    for (final line in _unfoldVcfLines(input)) {
      final upper = line.trim().toUpperCase();
      if (upper == 'BEGIN:VCARD') {
        current = <String>[];
      } else if (upper == 'END:VCARD') {
        if (current.isNotEmpty) {
          cards.add(current);
        }
        current = <String>[];
      } else if (current.isNotEmpty || upper.startsWith('VERSION:')) {
        current.add(line);
      }
    }

    for (var index = 0; index < cards.length; index++) {
      final values = <String, List<_VcfProperty>>{};
      for (final propertyLine in cards[index]) {
        final property = _parseVcfProperty(propertyLine);
        if (property != null) {
          values.putIfAbsent(property.name, () => <_VcfProperty>[]).add(property);
        }
      }
      final fn = values['FN']?.firstOrNull?.value.trim() ?? '';
      final n = values['N']?.firstOrNull?.value.split(';') ?? const <String>[];
      final family = n.isNotEmpty ? n[0].trim() : '';
      final given = n.length > 1 ? n[1].trim() : '';
      final displayName = fn.isNotEmpty
          ? fn
          : <String>[given, family].where((item) => item.isNotEmpty).join(' ').trim();
      final phones = <ImportPhoneValue>[];
      for (final tel in values['TEL'] ?? const <_VcfProperty>[]) {
        final raw = tel.value.trim();
        if (raw.isEmpty) {
          continue;
        }
        phones.add(
          phoneValue(
            raw,
            label: _vCardPhoneLabel(tel.parameters),
            defaultCountryCode: defaultCountryCode,
          ),
        );
      }
      rows.add(
        ImportContactRow(
          rowNumber: index + 1,
          displayName: displayName,
          givenName: given,
          familyName: family,
          organization: values['ORG']?.firstOrNull?.value.trim() ?? '',
          notes: values['NOTE']?.map((item) => item.value.trim()).join('\n') ?? '',
          phones: phones,
          tags: _vCardTags(values),
        ),
      );
    }
    return rows;
  }

  static List<ImportContactRow> parseCsv(
    String input, {
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
  }) {
    final withoutBom = input.startsWith('\uFEFF') ? input.substring(1) : input;
    final delimiter = _detectDelimiter(withoutBom);
    final rows = _parseDelimited(withoutBom, delimiter);
    if (rows.isEmpty) {
      return const <ImportContactRow>[];
    }
    final headers = rows.first
        .map((header) => header.replaceFirst('\uFEFF', '').trim())
        .toList(growable: false);
    final mapping = _CsvMapping.fromHeaders(headers, manualMapping);
    final output = <ImportContactRow>[];
    for (var index = 1; index < rows.length; index++) {
      final values = rows[index];
      if (values.every((item) => item.trim().isEmpty)) {
        continue;
      }
      String valueAt(int? column) {
        if (column == null || column < 0 || column >= values.length) {
          return '';
        }
        return values[column].trim();
      }

      final phoneValues = <ImportPhoneValue>[];
      for (final phoneColumn in mapping.phoneColumns) {
        final raw = valueAt(phoneColumn.index);
        if (raw.isEmpty) {
          continue;
        }
        phoneValues.add(
          phoneValue(
            raw,
            label: phoneColumn.label,
            defaultCountryCode: defaultCountryCode,
          ),
        );
      }
      final given = valueAt(mapping.givenName);
      final family = valueAt(mapping.familyName);
      final explicitName = valueAt(mapping.displayName);
      final displayName = explicitName.isNotEmpty
          ? explicitName
          : <String>[given, family].where((item) => item.isNotEmpty).join(' ').trim();
      output.add(
        ImportContactRow(
          rowNumber: index + 1,
          displayName: displayName,
          givenName: given,
          familyName: family,
          organization: valueAt(mapping.organization),
          notes: valueAt(mapping.notes),
          phones: phoneValues,
          tags: _splitTags(valueAt(mapping.tags)),
        ),
      );
    }
    return output;
  }

  static List<ImportContactRow> parseXlsx(
    List<int> bytes, {
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
  }) {
    final archive = ZipDecoder().decodeBytes(bytes, verify: false);
    final sheetFile = _archiveFile(archive, 'xl/worksheets/sheet1.xml');
    if (sheetFile == null) {
      return const <ImportContactRow>[];
    }
    final sharedFile = _archiveFile(archive, 'xl/sharedStrings.xml');
    final sharedStrings = sharedFile == null
        ? const <String>[]
        : _parseSharedStrings(utf8.decode(_archiveBytes(sharedFile), allowMalformed: true));
    final xml = utf8.decode(_archiveBytes(sheetFile), allowMalformed: true);
    final rows = <List<String>>[];
    for (final rowMatch in RegExp(r'<row\b[^>]*>(.*?)</row>', dotAll: true).allMatches(xml)) {
      final values = <String>[];
      for (final cellMatch in RegExp(r'<c\b([^>]*)>(.*?)</c>', dotAll: true)
          .allMatches(rowMatch.group(1) ?? '')) {
        final attributes = cellMatch.group(1) ?? '';
        final body = cellMatch.group(2) ?? '';
        final reference = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attributes)?.group(1);
        final column = reference == null ? values.length : _columnNumber(reference);
        while (values.length <= column) {
          values.add('');
        }
        final type = RegExp(r'\bt="([^"]+)"').firstMatch(attributes)?.group(1);
        final rawValue = RegExp(r'<v>(.*?)</v>', dotAll: true).firstMatch(body)?.group(1) ?? '';
        final inlineValue = RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).firstMatch(body)?.group(1);
        var value = inlineValue ?? rawValue;
        if (type == 's') {
          final sharedIndex = int.tryParse(rawValue);
          value = sharedIndex != null && sharedIndex >= 0 && sharedIndex < sharedStrings.length
              ? sharedStrings[sharedIndex]
              : '';
        }
        values[column] = _decodeXml(value);
      }
      rows.add(values);
    }
    if (rows.isEmpty) {
      return const <ImportContactRow>[];
    }
    return _rowsToContacts(
      rows,
      defaultCountryCode: defaultCountryCode,
      manualMapping: manualMapping,
    );
  }

  static List<String> _parseSharedStrings(String xml) {
    return RegExp(r'<si\b[^>]*>(.*?)</si>', dotAll: true)
        .allMatches(xml)
        .map(
          (match) => _decodeXml(
            RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true)
                    .allMatches(match.group(1) ?? '')
                    .map((part) => part.group(1) ?? '')
                    .join(),
          ),
        )
        .toList(growable: false);
  }

  static List<ImportContactRow> _rowsToContacts(
    List<List<String>> rows, {
    required String defaultCountryCode,
    Map<String, int>? manualMapping,
  }) {
    if (rows.isEmpty) {
      return const <ImportContactRow>[];
    }
    final headers = rows.first.map((item) => item.trim()).toList(growable: false);
    final mapping = _CsvMapping.fromHeaders(headers, manualMapping);
    final contacts = <ImportContactRow>[];
    for (var index = 1; index < rows.length; index++) {
      final values = rows[index];
      String valueAt(int? column) =>
          column != null && column >= 0 && column < values.length ? values[column].trim() : '';
      final phones = <ImportPhoneValue>[];
      for (final column in mapping.phoneColumns) {
        final raw = valueAt(column.index);
        if (raw.isEmpty) {
          continue;
        }
        phones.add(
          phoneValue(
            raw,
            label: column.label,
            defaultCountryCode: defaultCountryCode,
          ),
        );
      }
      final given = valueAt(mapping.givenName);
      final family = valueAt(mapping.familyName);
      final explicitName = valueAt(mapping.displayName);
      contacts.add(
        ImportContactRow(
          rowNumber: index + 1,
          displayName: explicitName.isNotEmpty
              ? explicitName
              : <String>[given, family].where((item) => item.isNotEmpty).join(' ').trim(),
          givenName: given,
          familyName: family,
          organization: valueAt(mapping.organization),
          notes: valueAt(mapping.notes),
          phones: phones,
          tags: _splitTags(valueAt(mapping.tags)),
        ),
      );
    }
    return contacts;
  }

  static ArchiveFile? _archiveFile(Archive archive, String name) {
    for (final file in archive.files) {
      if (file.name == name) {
        return file;
      }
    }
    return null;
  }

  static List<int> _archiveBytes(ArchiveFile file) {
    final content = file.content;
    if (content is List<int>) {
      return content;
    }
    if (content is Iterable<int>) {
      return content.toList(growable: false);
    }
    return const <int>[];
  }

  static int _columnNumber(String letters) {
    var result = 0;
    for (final code in letters.codeUnits) {
      result = result * 26 + code - 64;
    }
    return result - 1;
  }

  static String _decodeXml(String value) {
    return value
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
  }

  static String _detectDelimiter(String input) {
    final firstLine = input.split(RegExp(r'\r?\n')).firstWhere(
      (line) => line.trim().isNotEmpty,
      orElse: () => '',
    );
    final candidates = <String>[',', ';', '\t'];
    candidates.sort((a, b) => _countOutsideQuotes(firstLine, b).compareTo(_countOutsideQuotes(firstLine, a)));
    return candidates.first;
  }

  static int _countOutsideQuotes(String value, String delimiter) {
    var quoted = false;
    var count = 0;
    for (var index = 0; index < value.length; index++) {
      final character = value[index];
      if (character == '"') {
        if (quoted && index + 1 < value.length && value[index + 1] == '"') {
          index++;
        } else {
          quoted = !quoted;
        }
      } else if (!quoted && character == delimiter) {
        count++;
      }
    }
    return count;
  }

  static List<List<String>> _parseDelimited(String input, String delimiter) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var index = 0; index < input.length; index++) {
      final character = input[index];
      if (character == '"') {
        if (quoted && index + 1 < input.length && input[index + 1] == '"') {
          cell.write('"');
          index++;
        } else {
          quoted = !quoted;
        }
      } else if (!quoted && character == delimiter) {
        row.add(cell.toString());
        cell.clear();
      } else if (!quoted && (character == '\n' || character == '\r')) {
        if (character == '\r' && index + 1 < input.length && input[index + 1] == '\n') {
          index++;
        }
        row.add(cell.toString());
        cell.clear();
        rows.add(row);
        row = <String>[];
      } else {
        cell.write(character);
      }
    }
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      rows.add(row);
    }
    return rows;
  }

  static Iterable<String> _unfoldVcfLines(String input) sync* {
    final lines = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    var buffer = '';
    for (final line in lines) {
      if (line.startsWith(' ') || line.startsWith('\t')) {
        buffer += line.substring(1);
      } else if (buffer.endsWith('=') && line.isNotEmpty) {
        buffer = '${buffer.substring(0, buffer.length - 1)}$line';
      } else {
        if (buffer.isNotEmpty) {
          yield buffer;
        }
        buffer = line;
      }
    }
    if (buffer.isNotEmpty) {
      yield buffer;
    }
  }

  static _VcfProperty? _parseVcfProperty(String line) {
    final separator = line.indexOf(':');
    if (separator <= 0) {
      return null;
    }
    final left = line.substring(0, separator);
    var value = line.substring(separator + 1);
    final leftParts = left.split(';');
    final rawName = leftParts.first.toUpperCase();
    // Android Contacts and Samsung exports commonly qualify properties as
    // item1.TEL / item2.TEL. The property type is the suffix after the final
    // dot; parameters such as TYPE=CELL, PREF, and waid remain unchanged.
    final dot = rawName.lastIndexOf('.');
    final name = dot >= 0 ? rawName.substring(dot + 1) : rawName;
    final parameters = <String, String>{};
    for (final parameter in leftParts.skip(1)) {
      final equals = parameter.indexOf('=');
      if (equals < 0) {
        parameters[parameter.toUpperCase()] = parameter;
      } else {
        parameters[parameter.substring(0, equals).toUpperCase()] = parameter.substring(equals + 1);
      }
    }
    final encoding = parameters['ENCODING']?.toUpperCase();
    if (encoding == 'QUOTED-PRINTABLE' || value.contains(RegExp(r'=[0-9A-Fa-f]{2}'))) {
      value = _decodeQuotedPrintable(value);
    }
    return _VcfProperty(name: name, value: value, parameters: parameters);
  }

  static String _decodeQuotedPrintable(String value) {
    final bytes = <int>[];
    final text = value.replaceAll('=\n', '');
    for (var index = 0; index < text.length; index++) {
      if (text[index] == '=' && index + 2 < text.length) {
        final byte = int.tryParse(text.substring(index + 1, index + 3), radix: 16);
        if (byte != null) {
          bytes.add(byte);
          index += 2;
          continue;
        }
      }
      bytes.addAll(utf8.encode(text[index]));
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static List<String> _vCardTags(Map<String, List<_VcfProperty>> values) {
    final tags = <String>[];
    for (final property in values['CATEGORIES'] ?? const <_VcfProperty>[]) {
      for (final part in property.value.split(',')) {
        final tag = part.trim();
        if (tag.isNotEmpty && !tags.contains(tag)) {
          tags.add(tag);
        }
      }
    }
    return tags.toList(growable: false);
  }

  static List<String> _splitTags(String raw) {
    if (raw.trim().isEmpty) {
      return const <String>[];
    }
    final tags = <String>[];
    for (final part in raw.split(RegExp(r'[,;|]'))) {
      final tag = part.trim();
      if (tag.isNotEmpty && !tags.contains(tag)) {
        tags.add(tag);
      }
    }
    return tags.toList(growable: false);
  }

  static String _vCardPhoneLabel(Map<String, String> parameters) {
    final raw = parameters['TYPE'] ?? parameters['X-ABLABEL'] ?? 'mobile';
    final normalized = raw.split(',').first.toLowerCase();
    return switch (normalized) {
      'home' => 'home',
      'work' => 'work',
      'cell' || 'mobile' => 'mobile',
      'iphone' => 'mobile',
      _ => 'other',
    };
  }

  static bool _isServiceCode(String raw) {
    final compact = raw.replaceAll(RegExp(r'\s+'), '');
    return RegExp(r'^[*#][0-9٠-٩۰-۹*#]+$').hasMatch(compact);
  }

  static String? _incompleteReason(String raw, String normalized) {
    final digits = raw.replaceAll(RegExp(r'[^0-9٠-٩۰-۹]'), '');
    if (digits.isEmpty) {
      return 'لا يحتوي على أرقام هاتف';
    }
    if (digits.length < 9) {
      return 'يحتوي على ${digits.length} أرقام فقط؛ الرقم المحلي المتوقع أطول';
    }
    if (normalized.isEmpty) {
      return 'تعذر تطبيع الرقم إلى صيغة E.164';
    }
    return null;
  }

}

class _VcfProperty {
  final String name;
  final String value;
  final Map<String, String> parameters;

  const _VcfProperty({required this.name, required this.value, required this.parameters});
}

class _CsvPhoneColumn {
  final int index;
  final String label;

  const _CsvPhoneColumn(this.index, this.label);
}

class _CsvMapping {
  final int? displayName;
  final int? givenName;
  final int? familyName;
  final int? organization;
  final int? notes;
  final int? tags;
  final List<_CsvPhoneColumn> phoneColumns;

  const _CsvMapping({
    required this.displayName,
    required this.givenName,
    required this.familyName,
    required this.organization,
    required this.notes,
    required this.tags,
    required this.phoneColumns,
  });

  factory _CsvMapping.fromHeaders(List<String> headers, Map<String, int>? manual) {
    int? manualOr(String key, List<String> names) {
      final manualValue = manual?[key];
      if (manualValue != null) {
        return manualValue;
      }
      final normalizedNames = names.map(_headerKey).toSet();
      for (var index = 0; index < headers.length; index++) {
        final normalized = _headerKey(headers[index]);
        if (normalizedNames.contains(normalized)) {
          return index;
        }
      }
      return null;
    }

    final phones = <_CsvPhoneColumn>[];
    for (var index = 0; index < headers.length; index++) {
      final key = _headerKey(headers[index]);
      if (key.contains('phone') ||
          key.contains('mobile') ||
          key.contains('tel') ||
          key.contains('هاتف') ||
          key.contains('جوال') ||
          key.contains('موبايل')) {
        phones.add(_CsvPhoneColumn(index, key.contains('work') || key.contains('عمل') ? 'work' : 'mobile'));
      }
    }
    final manualPhone = manual?['phone'];
    if (manualPhone != null && phones.every((item) => item.index != manualPhone)) {
      phones.insert(0, _CsvPhoneColumn(manualPhone, 'mobile'));
    }
    return _CsvMapping(
      displayName: manualOr('displayName', <String>['name', 'fullname', 'displayname', 'الاسم', 'الاسم الكامل']),
      givenName: manualOr('givenName', <String>['given', 'givenname', 'firstname', 'first', 'الاسم الاول', 'الاسم الأول']),
      familyName: manualOr('familyName', <String>['family', 'familyname', 'lastname', 'last', 'اسم العائلة']),
      organization: manualOr('organization', <String>['organization', 'company', 'org', 'الجهة', 'الشركة']),
      notes: manualOr('notes', <String>['notes', 'note', 'ملاحظات', 'ملاحظة']),
      tags: manualOr('tags', <String>['tags', 'tag', 'categories', 'category', 'تصنيف', 'التصنيف']),
      phoneColumns: phones,
    );
  }

  static String _headerKey(String header) {
    return ArabicTextNormalizer.normalize(header)
        .toLowerCase()
        .replaceAll(RegExp(r'[\s_\-./]+'), '');
  }
}

/// Runs parsing, normalization, and duplicate classification away from the UI
/// isolate. The request/result boundary is JSON-like so it remains safe for
/// Dart's isolate message passing on Android and desktop tests.
class ImportEngine {
  const ImportEngine._();

  static Future<ImportAnalysis> analyzeBytes({
    required ImportSourceType sourceType,
    required String sourceLabel,
    required List<int> bytes,
    required List<ExistingEntityForDuplicate> existing,
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
  }) async {
    final result = await _runIsolate(<String, Object?>{
      'mode': 'bytes',
      'sourceType': sourceType.wireValue,
      'sourceLabel': sourceLabel,
      'bytes': bytes,
      'defaultCountryCode': defaultCountryCode,
      'manualMapping': manualMapping,
      'existing': existing.map((item) => item.toJson()).toList(growable: false),
    });
    return _analysisFromJson(result);
  }

  static Future<ImportAnalysis> analyzeDeviceContacts({
    required String sourceLabel,
    required List<DeviceContactInput> contacts,
    required List<ExistingEntityForDuplicate> existing,
    String defaultCountryCode = '+967',
  }) async {
    final result = await _runIsolate(<String, Object?>{
      'mode': 'rows',
      'sourceType': ImportSourceType.deviceContacts.wireValue,
      'sourceLabel': sourceLabel,
      'defaultCountryCode': defaultCountryCode,
      'rows': contacts
          .map(
            (contact) => ImportContactRow(
              rowNumber: 0,
              displayName: contact.displayName,
              givenName: contact.givenName,
              familyName: contact.familyName,
              organization: contact.organization,
              notes: contact.notes,
              tags: contact.tags,
              phones: contact.phones
                  .map(
                    (phone) => ImportParsers.phoneValue(
                      phone.number,
                      label: phone.label,
                      defaultCountryCode: defaultCountryCode,
                    ),
                  )
                  .toList(growable: false),
            ),
          )
          .map((row) => row.toJson())
          .toList(growable: false),
      'existing': existing.map((item) => item.toJson()).toList(growable: false),
    });
    return _analysisFromJson(result);
  }

  static Future<ImportAnalysis> analyzeRows({
    required ImportSourceType sourceType,
    required String sourceLabel,
    required List<ImportContactRow> rows,
    required List<ExistingEntityForDuplicate> existing,
  }) async {
    final result = await _runIsolate(<String, Object?>{
      'mode': 'rows',
      'sourceType': sourceType.wireValue,
      'sourceLabel': sourceLabel,
      'rows': rows.map((row) => row.toJson()).toList(growable: false),
      'existing': existing.map((item) => item.toJson()).toList(growable: false),
    });
    return _analysisFromJson(result);
  }

  static Future<Map<String, Object?>> _runIsolate(Map<String, Object?> request) {
    return Isolate.run<Map<String, Object?>>(() => _analyzeRequest(request));
  }

  static Map<String, Object?> _analyzeRequest(Map<String, Object?> request) {
    final started = DateTime.now();
    final sourceType = ImportSourceTypeWire.fromWire(request['sourceType'] as String?);
    final defaultCountryCode = request['defaultCountryCode'] as String? ?? '+967';
    final mode = request['mode'] as String? ?? 'bytes';
    List<ImportContactRow> rows;
    if (mode == 'rows') {
      rows = (request['rows'] as List<Object?>? ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((row) => ImportContactRow.fromJson(
                row.map((key, value) => MapEntry(key.toString(), value)),
              ))
          .toList(growable: false);
    } else {
      final bytes = (request['bytes'] as List<Object?>? ?? const <Object?>[])
          .whereType<num>()
          .map((value) => value.toInt())
          .toList(growable: false);
      rows = switch (sourceType) {
        ImportSourceType.vcf => ImportParsers.parseVcf(
            utf8.decode(bytes, allowMalformed: true),
            defaultCountryCode: defaultCountryCode,
          ),
        ImportSourceType.csv => ImportParsers.parseCsv(
            utf8.decode(bytes, allowMalformed: true),
            defaultCountryCode: defaultCountryCode,
            manualMapping: _manualMapping(request['manualMapping']),
          ),
        ImportSourceType.xlsx => ImportParsers.parseXlsx(
            bytes,
            defaultCountryCode: defaultCountryCode,
            manualMapping: _manualMapping(request['manualMapping']),
          ),
        ImportSourceType.deviceContacts => const <ImportContactRow>[],
      };
    }

    final existing = (request['existing'] as List<Object?>? ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map((item) => ExistingEntityForDuplicate.fromJson(
              item.map((key, value) => MapEntry(key.toString(), value)),
            ))
        .toList(growable: false);
    final candidates = <ImportCandidate>[];
    final priorByPhone = <String, ImportCandidate>{};
    final priorByName = <String, ImportCandidate>{};
    final priorByNameBucket = <String, List<ImportCandidate>>{};
    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      final rowNumber = row.rowNumber == 0 ? index + 1 : row.rowNumber;
      final adjustedRow = row.rowNumber == rowNumber
          ? row
          : ImportContactRow(
              rowNumber: rowNumber,
              displayName: row.displayName,
              givenName: row.givenName,
              familyName: row.familyName,
              organization: row.organization,
              notes: row.notes,
              phones: row.phones,
              tags: row.tags,
            );
      final candidateId = UuidValue.stable(
        'import-candidate-${sourceType.wireValue}-$rowNumber-${ArabicTextNormalizer.normalize(row.displayName)}',
      );
      final matches = _findMatches(
        adjustedRow,
        existing,
        priorByPhone: priorByPhone,
        priorByName: priorByName,
        priorByNameBucket: priorByNameBucket,
      );
      final hasExact = matches.any((match) => match.reason == DuplicateMatchReason.exactE164);
      final hasPossible = matches.any((match) => match.reason != DuplicateMatchReason.exactE164);
      final classification = hasExact
          ? ImportClassification.exactPhone
          : hasPossible
              ? ImportClassification.possibleDuplicate
              : adjustedRow.hasServiceCode
                  ? ImportClassification.serviceCode
                  : adjustedRow.hasNoPhone
                      ? ImportClassification.noPhone
                      : adjustedRow.hasIncompletePhone
                          ? ImportClassification.incompletePhone
                          : ImportClassification.newRecord;
      final candidate = ImportCandidate(
        candidateId: candidateId,
        row: adjustedRow,
        classification: classification,
        matches: matches,
        decision: switch (classification) {
          ImportClassification.newRecord => ImportDecision.createNew,
          ImportClassification.serviceCode => ImportDecision.skip,
          _ => ImportDecision.review,
        },
      );
      candidates.add(candidate);
      for (final phone in adjustedRow.phones.where((phone) => phone.normalizedE164.isNotEmpty)) {
        priorByPhone.putIfAbsent(phone.normalizedE164, () => candidate);
      }
      final normalizedName = ArabicTextNormalizer.normalize(adjustedRow.displayName);
      if (normalizedName.isNotEmpty) {
        priorByName.putIfAbsent(normalizedName, () => candidate);
        priorByNameBucket.putIfAbsent(_nameBucket(normalizedName), () => <ImportCandidate>[]).add(candidate);
      }
    }
    return <String, Object?>{
      'sourceType': sourceType.wireValue,
      'sourceLabel': request['sourceLabel'] as String? ?? sourceType.arabicLabel,
      'elapsedMilliseconds': DateTime.now().difference(started).inMilliseconds,
      'candidates': candidates.map((candidate) => candidate.toJson()).toList(growable: false),
    };
  }

  static Map<String, int>? _manualMapping(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    return raw.map((key, value) => MapEntry(key.toString(), (value as num).toInt()));
  }

  static ImportAnalysis _analysisFromJson(Map<String, Object?> json) {
    final rawCandidates = (json['candidates'] as List<Object?>? ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map((candidate) => ImportCandidate.fromJson(
              candidate.map((key, value) => MapEntry(key.toString(), value)),
            ))
        .toList(growable: false);
    return ImportAnalysis(
      sourceType: ImportSourceTypeWire.fromWire(json['sourceType'] as String?),
      sourceLabel: json['sourceLabel'] as String? ?? '',
      candidates: rawCandidates,
      elapsedMilliseconds: (json['elapsedMilliseconds'] as num?)?.toInt() ?? 0,
    );
  }

  static List<DuplicateMatch> _findMatches(
    ImportContactRow row,
    List<ExistingEntityForDuplicate> existing, {
    required Map<String, ImportCandidate> priorByPhone,
    required Map<String, ImportCandidate> priorByName,
    required Map<String, List<ImportCandidate>> priorByNameBucket,
  }) {
    final normalizedName = ArabicTextNormalizer.normalize(row.displayName);
    final incomingPhones = row.phones
        .map((phone) => phone.normalizedE164)
        .where((phone) => phone.isNotEmpty)
        .toSet();
    final matches = <DuplicateMatch>[];
    for (final entity in existing) {
      final sharedPhone = incomingPhones.intersection(entity.normalizedPhones.toSet());
      if (sharedPhone.isNotEmpty) {
        matches.add(
          DuplicateMatch(
            existingEntityId: entity.id,
            existingDisplayName: entity.displayName,
            reason: DuplicateMatchReason.exactE164,
            confidenceScore: 1,
            matchingE164: sharedPhone.first,
          ),
        );
        continue;
      }
      if (normalizedName.isNotEmpty && normalizedName == entity.normalizedName) {
        matches.add(
          DuplicateMatch(
            existingEntityId: entity.id,
            existingDisplayName: entity.displayName,
            reason: DuplicateMatchReason.exactNormalizedName,
            confidenceScore: .9,
          ),
        );
        continue;
      }
      final score = _nameSimilarity(normalizedName, entity.normalizedName);
      if (score >= .72) {
        matches.add(
          DuplicateMatch(
            existingEntityId: entity.id,
            existingDisplayName: entity.displayName,
            reason: DuplicateMatchReason.similarName,
            confidenceScore: score,
          ),
        );
      }
    }

    final intraMatchesByCandidate = <String, DuplicateMatch>{};
    for (final phone in incomingPhones) {
      final prior = priorByPhone[phone];
      if (prior != null) {
        intraMatchesByCandidate[prior.candidateId] = DuplicateMatch(
          matchedCandidateId: prior.candidateId,
          existingDisplayName: prior.row.displayName,
          reason: DuplicateMatchReason.exactE164,
          confidenceScore: 1,
          matchingE164: phone,
        );
      }
    }
    final exactNamePrior = priorByName[normalizedName];
    if (exactNamePrior != null && !intraMatchesByCandidate.containsKey(exactNamePrior.candidateId)) {
      intraMatchesByCandidate[exactNamePrior.candidateId] = DuplicateMatch(
        matchedCandidateId: exactNamePrior.candidateId,
        existingDisplayName: exactNamePrior.row.displayName,
        reason: DuplicateMatchReason.exactNormalizedName,
        confidenceScore: .9,
      );
    }
    // Generated exports and CRM snapshots often append a row/account number
    // to a person's name. Do not turn "أحمد 1" and "أحمد 2" into a fuzzy
    // duplicate pair; exact normalized-name matches are still handled above.
    // Skipping fuzzy scans for digit-bearing names also keeps a 5,000-row
    // batch bounded instead of comparing every numbered sibling.
    if (normalizedName.isNotEmpty && !_containsDigit(normalizedName)) {
      for (final prior in priorByNameBucket[_nameBucket(normalizedName)] ?? const <ImportCandidate>[]) {
        if (intraMatchesByCandidate.containsKey(prior.candidateId)) {
          continue;
        }
        final score = _nameSimilarity(normalizedName, ArabicTextNormalizer.normalize(prior.row.displayName));
        if (score >= .72) {
          intraMatchesByCandidate[prior.candidateId] = DuplicateMatch(
            matchedCandidateId: prior.candidateId,
            existingDisplayName: prior.row.displayName,
            reason: DuplicateMatchReason.similarName,
            confidenceScore: score,
          );
          // One strong intra-file name match is enough to require review and
          // prevents a large file with a common Arabic prefix from becoming
          // an O(n²) comparison.
          break;
        }
      }
    }
    matches.addAll(intraMatchesByCandidate.values);
    matches.sort((a, b) {
      final reason = _reasonRank(a.reason).compareTo(_reasonRank(b.reason));
      return reason != 0 ? reason : b.confidenceScore.compareTo(a.confidenceScore);
    });
    return matches;
  }

  static String _nameBucket(String normalizedName) {
    if (normalizedName.length <= 2) {
      return normalizedName;
    }
    return normalizedName.substring(0, 2);
  }

  static bool _containsDigit(String value) => RegExp(r'[0-9٠-٩۰-۹]').hasMatch(value);

  static int _reasonRank(DuplicateMatchReason reason) => switch (reason) {
        DuplicateMatchReason.exactE164 => 0,
        DuplicateMatchReason.exactNormalizedName => 1,
        DuplicateMatchReason.similarName => 2,
      };

  static double _nameSimilarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) {
      return 0;
    }
    if (a == b) {
      return 1;
    }
    final distance = _levenshtein(a, b);
    final longest = a.length > b.length ? a.length : b.length;
    return longest == 0 ? 0 : 1 - (distance / longest);
  }

  static int _levenshtein(String a, String b) {
    final previous = List<int>.generate(b.length + 1, (index) => index);
    for (var i = 0; i < a.length; i++) {
      var diagonal = previous[0];
      previous[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final above = previous[j + 1];
        final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
        previous[j + 1] = [previous[j + 1] + 1, previous[j] + 1, diagonal + cost].reduce((x, y) => x < y ? x : y);
        diagonal = above;
      }
    }
    return previous.last;
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
