import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:archive/archive.dart';

import '../../../core/identity/uuid_value.dart';
import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/phone/phone_number_normalizer.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../domain/import_models.dart';

typedef ImportAnalysisProgressCallback = void Function(ImportProgress progress);
typedef ImportParseProgressCallback = void Function(int processed, int total);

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
    bool normalizePhones = true,
    ImportParseProgressCallback? onProgress,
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

    onProgress?.call(0, cards.length);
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
          _parsedPhoneValue(
            raw,
            label: _vCardPhoneLabel(tel.parameters),
            defaultCountryCode: defaultCountryCode,
            normalizePhones: normalizePhones,
          ),
        );
      }
      rows.add(
        ImportContactRow(
          rowNumber: index + 1,
          displayName: displayName,
          givenName: given,
          familyName: family,
          emails: values['EMAIL']?.map((entry) => entry.value.trim()).toList() ?? const <String>[],
          organization: values['ORG']?.firstOrNull?.value.trim() ?? '',
          notes: values['NOTE']?.map((item) => item.value.trim()).join('\n') ?? '',
          phones: phones,
          tags: _vCardTags(values),
        ),
      );
      onProgress?.call(index + 1, cards.length);
    }
    return rows;
  }

  static List<ImportContactRow> parseCsv(
    String input, {
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
    bool normalizePhones = true,
    ImportParseProgressCallback? onProgress,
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
    onProgress?.call(0, rows.length - 1);
    for (var index = 1; index < rows.length; index++) {
      final values = rows[index];
      if (values.every((item) => item.trim().isEmpty)) {
        onProgress?.call(index, rows.length - 1);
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
          _parsedPhoneValue(
            raw,
            label: phoneColumn.label,
            defaultCountryCode: defaultCountryCode,
            normalizePhones: normalizePhones,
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
          emails: [if (valueAt(mapping.email).isNotEmpty) valueAt(mapping.email)],
          organization: valueAt(mapping.organization),
          notes: valueAt(mapping.notes),
          phones: phoneValues,
          tags: _splitTags(valueAt(mapping.tags)),
        ),
      );
      onProgress?.call(index, rows.length - 1);
    }
    return output;
  }

  static List<ImportContactRow> parseXlsx(
    List<int> bytes, {
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
    bool normalizePhones = true,
    ImportParseProgressCallback? onProgress,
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
      normalizePhones: normalizePhones,
      onProgress: onProgress,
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
    bool normalizePhones = true,
    ImportParseProgressCallback? onProgress,
  }) {
    if (rows.isEmpty) {
      return const <ImportContactRow>[];
    }
    final headers = rows.first.map((item) => item.trim()).toList(growable: false);
    final mapping = _CsvMapping.fromHeaders(headers, manualMapping);
    final contacts = <ImportContactRow>[];
    onProgress?.call(0, rows.length - 1);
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
          _parsedPhoneValue(
            raw,
            label: column.label,
            defaultCountryCode: defaultCountryCode,
            normalizePhones: normalizePhones,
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
          emails: [if (valueAt(mapping.email).isNotEmpty) valueAt(mapping.email)],
          organization: valueAt(mapping.organization),
          notes: valueAt(mapping.notes),
          phones: phones,
          tags: _splitTags(valueAt(mapping.tags)),
        ),
      );
      onProgress?.call(index, rows.length - 1);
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
    final normalizedTags = <String>{};
    for (final property in values['CATEGORIES'] ?? const <_VcfProperty>[]) {
      for (final part in property.value.split(',')) {
        final tag = part.trim();
        final normalized = ArabicTextNormalizer.normalizeForComparison(tag);
        if (normalized.isNotEmpty && normalizedTags.add(normalized)) tags.add(tag);
      }
    }
    return tags.toList(growable: false);
  }

  static List<String> _splitTags(String raw) {
    if (raw.trim().isEmpty) {
      return const <String>[];
    }
    final tags = <String>[];
    final normalizedTags = <String>{};
    for (final part in raw.split(RegExp(r'[,;|]'))) {
      final tag = part.trim();
      final normalized = ArabicTextNormalizer.normalizeForComparison(tag);
      if (normalized.isNotEmpty && normalizedTags.add(normalized)) tags.add(tag);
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

  // Public parser calls retain their normalized-phone contract. The worker
  // defers this work so parsing and normalization have separate delta laps.
  static ImportPhoneValue _parsedPhoneValue(
    String raw, {
    required String label,
    required String defaultCountryCode,
    required bool normalizePhones,
  }) => normalizePhones
      ? phoneValue(raw, label: label, defaultCountryCode: defaultCountryCode)
      : ImportPhoneValue(
          rawNumber: raw.trim(),
          label: label,
          normalizedE164: '',
          isIncomplete: false,
        );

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
  final int? email;
  final int? organization;
  final int? notes;
  final int? tags;
  final List<_CsvPhoneColumn> phoneColumns;

  const _CsvMapping({
    required this.displayName,
    required this.givenName,
    required this.familyName,
    required this.email,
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
      email: manualOr('email', ['email', 'البريد الإلكتروني']),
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

/// Cancellation is a separate, non-PII outcome, not a malformed-source error.
class ImportAnalysisCancelled implements Exception {
  const ImportAnalysisCancelled();

  @override
  String toString() => 'تم إلغاء التحليل دون تغيير البيانات.';
}

/// One-shot, read-only analysis worker. Cancellation and timeout both kill
/// the actual isolate (including a spawn/cancel race), cancel the subscription,
/// and close its receive port. No database handle ever reaches this worker.
class ImportAnalysisWorker {
  Isolate? _isolate;
  ReceivePort? _port;
  StreamSubscription<dynamic>? _subscription;
  Completer<Map<String, Object?>>? _completion;
  bool _started = false;
  bool _closed = false;
  bool _cancelled = false;

  bool get isRunning => _started && !_closed;
  bool get hasOpenPort => _port != null;
  bool get isCancelled => _cancelled;

  Future<ImportAnalysis> analyze({
    required ImportSourceType sourceType,
    required String sourceLabel,
    required List<ExistingEntityForDuplicate> existing,
    List<int>? bytes,
    List<DeviceContactInput>? contacts,
    List<ImportContactRow>? rows,
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
    ImportAnalysisProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    if (_cancelled) {
      throw const ImportAnalysisCancelled();
    }
    if (_started) {
      throw StateError('Use a fresh analysis worker for each import.');
    }
    _started = true;
    // Only shape data here; normalization belongs to the worker isolate.
    final contactRows = contacts?.map(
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
              (phone) => ImportPhoneValue(
                rawNumber: phone.number,
                label: phone.label,
                normalizedE164: '',
                isIncomplete: false,
              ),
            )
            .toList(growable: false),
      ),
    );
    final request = <String, Object?>{
      'mode': bytes == null ? 'rows' : 'bytes',
      'normalizePhones': rows == null,
      'sourceType': sourceType.wireValue,
      'sourceLabel': sourceLabel,
      'bytes': bytes,
      'defaultCountryCode': defaultCountryCode,
      'manualMapping': manualMapping,
      'rows': (rows ?? contactRows ?? const <ImportContactRow>[])
          .map((row) => row.toJson())
          .toList(growable: false),
      'existing': existing.map((item) => item.toJson()).toList(growable: false),
    };
    final completion = Completer<Map<String, Object?>>();
    _completion = completion;
    final port = ReceivePort();
    _port = port;
    _subscription = port.listen((dynamic message) {
      if (completion.isCompleted) {
        return;
      }
      if (message is Map<String, Object?>) {
        switch (message['type']) {
          case 'progress':
            onProgress?.call(
              ImportProgress(
                phase: message['phase'] as String,
                processed: message['processed'] as int,
                total: message['total'] as int,
              ),
            );
          case 'result':
            completion.complete(message['analysis']! as Map<String, Object?>);
          default:
            completion.completeError(_analysisError());
        }
      } else {
        // onError and unexpected onExit messages are intentionally sanitized:
        // parser exceptions may contain source text and must not reach logs.
        completion.completeError(_analysisError());
      }
    });
    try {
      unawaited(
        Isolate.spawn<Map<String, Object?>>(
          _importAnalysisEntryPoint,
          <String, Object?>{'request': request, 'port': port.sendPort},
          onError: port.sendPort,
          onExit: port.sendPort,
          errorsAreFatal: true,
          debugName: 'import-analysis',
        ).then<void>(
          (isolate) {
            if (_closed) {
              isolate.kill(priority: Isolate.immediate);
            } else {
              _isolate = isolate;
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!completion.isCompleted) {
              completion.completeError(_analysisError());
            }
          },
        ),
      );
      // This timeout covers spawn + all analysis phases, not just the wait
      // for the last message. The finally block kills timed-out computation.
      final json = await completion.future.timeout(timeout);
      return ImportEngine._analysisFromJson(json);
    } finally {
      _close();
    }
  }

  void cancel() {
    _cancelled = true;
    final completion = _completion;
    if (completion != null && !completion.isCompleted) {
      completion.completeError(const ImportAnalysisCancelled());
    }
    _close();
  }

  void _close() {
    _closed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _port?.close();
    _port = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  static StateError _analysisError() =>
      StateError('تعذر تحليل المصدر محلياً. تحقق من تنسيق الملف ثم أعد المحاولة.');
}

void _importAnalysisEntryPoint(Map<String, Object?> message) {
  final port = message['port']! as SendPort;
  final request = message['request']! as Map<String, Object?>;
  var previousPhase = '';
  var previousProcessed = -1;
  void progress(String phase, int processed, int total) {
    if (phase != previousPhase ||
        processed == 0 ||
        processed == total ||
        processed - previousProcessed >= ImportEngine.progressInterval) {
      port.send(<String, Object?>{
        'type': 'progress',
        'phase': phase,
        'processed': processed,
        'total': total,
      });
      previousPhase = phase;
      previousProcessed = processed;
    }
  }

  try {
    final analysis = ImportEngine._analyzeRequest(request, progress);
    Isolate.exit(port, <String, Object?>{'type': 'result', 'analysis': analysis});
  } catch (_) {
    // Never send source-dependent exception text or stack traces.
    Isolate.exit(port, <String, Object?>{'type': 'error'});
  }
}

/// Indexed exact lookups plus bounded fuzzy review, all off the UI isolate.
class ImportEngine {
  const ImportEngine._();

  static const int maxBucketSize = 150;
  static const int maxComparisonsPerRow = 40;
  static const int maxExactMatchesPerRow = 40;
  static const int progressInterval = 200;

  static Future<ImportAnalysis> analyzeBytes({
    required ImportSourceType sourceType,
    required String sourceLabel,
    required List<int> bytes,
    required List<ExistingEntityForDuplicate> existing,
    String defaultCountryCode = '+967',
    Map<String, int>? manualMapping,
    ImportAnalysisWorker? worker,
    ImportAnalysisProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) => (worker ?? ImportAnalysisWorker()).analyze(
    sourceType: sourceType,
    sourceLabel: sourceLabel,
    bytes: bytes,
    existing: existing,
    defaultCountryCode: defaultCountryCode,
    manualMapping: manualMapping,
    onProgress: onProgress,
    timeout: timeout,
  );

  static Future<ImportAnalysis> analyzeDeviceContacts({
    required String sourceLabel,
    required List<DeviceContactInput> contacts,
    required List<ExistingEntityForDuplicate> existing,
    String defaultCountryCode = '+967',
    ImportAnalysisWorker? worker,
    ImportAnalysisProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) => (worker ?? ImportAnalysisWorker()).analyze(
    sourceType: ImportSourceType.deviceContacts,
    sourceLabel: sourceLabel,
    contacts: contacts,
    existing: existing,
    defaultCountryCode: defaultCountryCode,
    onProgress: onProgress,
    timeout: timeout,
  );

  static Future<ImportAnalysis> analyzeRows({
    required ImportSourceType sourceType,
    required String sourceLabel,
    required List<ImportContactRow> rows,
    required List<ExistingEntityForDuplicate> existing,
    ImportAnalysisWorker? worker,
    ImportAnalysisProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) => (worker ?? ImportAnalysisWorker()).analyze(
    sourceType: sourceType,
    sourceLabel: sourceLabel,
    rows: rows,
    existing: existing,
    onProgress: onProgress,
    timeout: timeout,
  );

  static Map<String, Object?> _analyzeRequest(
    Map<String, Object?> request,
    void Function(String phase, int processed, int total) progress,
  ) {
    final watch = Stopwatch()..start();
    var lastLap = 0;
    int lapMs() {
      final now = watch.elapsedMilliseconds;
      final delta = now - lastLap;
      lastLap = now;
      return delta;
    }

    final sourceType = ImportSourceTypeWire.fromWire(request['sourceType'] as String?);
    final defaultCountryCode = request['defaultCountryCode'] as String? ?? '+967';
    progress('parse', 0, 0);
    var parseTotal = 0;
    void parseProgress(int processed, int total) {
      parseTotal = total;
      progress('parse', processed, total);
    }

    final List<ImportContactRow> rows;
    if (request['mode'] == 'rows') {
      final rawRows = request['rows'] as List<Map<String, Object?>>;
      rows = <ImportContactRow>[];
      for (var index = 0; index < rawRows.length; index++) {
        rows.add(ImportContactRow.fromJson(rawRows[index]));
        parseProgress(index + 1, rawRows.length);
      }
    } else {
      final bytes = request['bytes']! as List<int>;
      rows = switch (sourceType) {
        ImportSourceType.vcf => ImportParsers.parseVcf(
          utf8.decode(bytes, allowMalformed: true),
          defaultCountryCode: defaultCountryCode,
          normalizePhones: false,
          onProgress: parseProgress,
        ),
        ImportSourceType.csv => ImportParsers.parseCsv(
          utf8.decode(bytes, allowMalformed: true),
          defaultCountryCode: defaultCountryCode,
          manualMapping: _manualMapping(request['manualMapping']),
          normalizePhones: false,
          onProgress: parseProgress,
        ),
        ImportSourceType.xlsx => ImportParsers.parseXlsx(
          bytes,
          defaultCountryCode: defaultCountryCode,
          manualMapping: _manualMapping(request['manualMapping']),
          normalizePhones: false,
          onProgress: parseProgress,
        ),
        ImportSourceType.deviceContacts => const <ImportContactRow>[],
      };
    }
    progress('parse', parseTotal, parseTotal);
    final parseMs = lapMs();

    final rawExisting = request['existing']! as List<Map<String, Object?>>;
    final normalizationTotal = rawExisting.length + rows.length;
    progress('normalize', 0, normalizationTotal);
    final databaseIndex = _DuplicateIndex();
    final syntax = PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode);
    for (var index = 0; index < rawExisting.length; index++) {
      final entity = ExistingEntityForDuplicate.fromJson(rawExisting[index]);
      final target = _MatchTarget(
        id: entity.id,
        displayName: entity.displayName,
        normalizedName: ArabicTextNormalizer.normalizeForComparison(entity.displayName),
      );
      databaseIndex.add(
        target,
        entity.normalizedPhones
            .where((phone) => syntax.classify(phone).plausible)
            .map((phone) => normalizePhoneNumber(phone, defaultCountryCode: defaultCountryCode))
            .toSet(),
      );
      progress('normalize', index + 1, normalizationTotal);
    }
    final normalizedRows = <_NormalizedImportRow>[];
    final fileBuckets = <String, _FuzzyBucket>{};
    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      final rowNumber = row.rowNumber == 0 ? index + 1 : row.rowNumber;
      final normalizedName = ArabicTextNormalizer.normalizeForComparison(row.displayName);
      final adjustedRow = ImportContactRow(
        rowNumber: rowNumber,
        displayName: row.displayName,
        givenName: row.givenName,
        familyName: row.familyName,
        emails: row.emails,
        organization: row.organization,
        notes: row.notes,
        tags: row.tags,
        phones: row.phones
            .map((phone) {
              // analyzeRows accepts already-normalized rows. Preserve the caller's
              // country and incomplete/service-code verdicts; canonicalize only
              // the supplied identity key rather than guessing from its raw text.
              final value = request['normalizePhones'] == true
                  ? ImportParsers.phoneValue(
                      phone.rawNumber,
                      label: phone.label,
                      defaultCountryCode: defaultCountryCode,
                    )
                  : ImportPhoneValue(
                      rawNumber: phone.rawNumber,
                      label: phone.label,
                      normalizedE164: phone.normalizedE164.isEmpty
                          ? ''
                          : normalizePhoneNumber(
                              phone.normalizedE164,
                              defaultCountryCode: defaultCountryCode,
                            ),
                      isIncomplete: phone.isIncomplete,
                      isServiceCode: phone.isServiceCode,
                      incompleteReason: phone.incompleteReason,
                    );
              // Invalid/service values retain raw text for triage, but must
              // never acquire an identity or be inserted as usable phones.
              return value.isUsable
                  ? value
                  : ImportPhoneValue(
                      rawNumber: value.rawNumber,
                      label: value.label,
                      normalizedE164: '',
                      isIncomplete: value.isIncomplete,
                      isServiceCode: value.isServiceCode,
                      incompleteReason: value.incompleteReason,
                    );
            })
            .toList(growable: false),
      );
      final target = _MatchTarget(
        id: UuidValue.stable(
          'import-candidate-${sourceType.wireValue}-$rowNumber-${ArabicTextNormalizer.normalize(row.displayName)}',
        ),
        displayName: row.displayName,
        normalizedName: normalizedName,
        rowIndex: index,
      );
      normalizedRows.add(_NormalizedImportRow(adjustedRow, target, syntax, preNormalized: request['normalizePhones'] != true));
      if (normalizedName.isNotEmpty) {
        fileBuckets.putIfAbsent(_nameBucket(normalizedName), _FuzzyBucket.new).add(target);
      }
      progress('normalize', rawExisting.length + index + 1, normalizationTotal);
    }
    final normalizeMs = lapMs();

    progress('deduplicate', 0, normalizedRows.length);
    final stats = _ImportMatchStats();
    final candidates = <ImportCandidate>[];
    final priorByPhone = <String, _MatchTarget>{};
    final priorByName = <String, _MatchTarget>{};
    for (var index = 0; index < normalizedRows.length; index++) {
      final incoming = normalizedRows[index];
      final result = _findMatches(
        incoming,
        databaseIndex,
        fileBuckets,
        priorByPhone: priorByPhone,
        priorByName: priorByName,
        stats: stats,
      );
      // Name similarity and bounded buckets are advisory only. Keeping them
      // out of matches also prevents preview persistence/UI from suggesting
      // a merge against a name-only target.
      final matches = result.matches
          .where((match) => match.reason == DuplicateMatchReason.exactE164)
          .toList(growable: false);
      final postImportReviewSuggested =
          result.truncated ||
          result.matches.any((match) => match.reason != DuplicateMatchReason.exactE164);
      final row = incoming.row;
      final ImportClassification classification;
      if (row.hasUsablePhone) {
        classification = matches.isEmpty
            ? ImportClassification.newRecord
            : ImportClassification.exactPhone;
      } else if (row.hasServiceCode) {
        classification = ImportClassification.serviceCode;
      } else if (row.hasNoPhone) {
        classification = ImportClassification.noPhone;
      } else {
        classification = ImportClassification.incompletePhone;
      }
      candidates.add(
        ImportCandidate(
          candidateId: incoming.target.id,
          row: row,
          classification: classification,
          matches: matches,
          matchSearchTruncated: result.truncated,
          postImportReviewSuggested: postImportReviewSuggested,
          decision: switch (classification) {
            ImportClassification.newRecord => ImportDecision.createNew,
            ImportClassification.exactPhone => ImportDecision.review,
            _ => ImportDecision.skip,
          },
        ),
      );
      for (final phone in incoming.phones) {
        priorByPhone.putIfAbsent(phone, () => incoming.target);
      }
      if (incoming.target.normalizedName.isNotEmpty) {
        priorByName.putIfAbsent(incoming.target.normalizedName, () => incoming.target);
      }
      progress('deduplicate', index + 1, normalizedRows.length);
    }
    final serialized = candidates.map((candidate) => candidate.toJson()).toList(growable: false);
    final deduplicateMs = lapMs();
    final totalMs = watch.elapsedMilliseconds;
    return <String, Object?>{
      'sourceType': sourceType.wireValue,
      'sourceLabel': request['sourceLabel'] as String? ?? sourceType.arabicLabel,
      'elapsedMilliseconds': totalMs,
      'metrics': ImportAnalysisMetrics(
        comparisons: stats.comparisons,
        skippedBucketCount: stats.skippedBuckets.length,
        parseMs: parseMs,
        normalizeMs: normalizeMs,
        deduplicateMs: deduplicateMs,
        totalMs: totalMs,
      ).toJson(),
      'candidates': serialized,
    };
  }

  static Map<String, int>? _manualMapping(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    return raw.map((key, value) => MapEntry(key.toString(), (value as num).toInt()));
  }

  static ImportAnalysis _analysisFromJson(Map<String, Object?> json) => ImportAnalysis(
    sourceType: ImportSourceTypeWire.fromWire(json['sourceType'] as String?),
    sourceLabel: json['sourceLabel'] as String? ?? '',
    candidates: (json['candidates']! as List<Map<String, Object?>>)
        .map(ImportCandidate.fromJson)
        .toList(growable: false),
    elapsedMilliseconds: (json['elapsedMilliseconds']! as num).toInt(),
    metrics: ImportAnalysisMetrics.fromJson(json['metrics']! as Map<String, Object?>),
  );

  static _RowMatches _findMatches(
    _NormalizedImportRow incoming,
    _DuplicateIndex existing,
    Map<String, _FuzzyBucket> fileBuckets, {
    required Map<String, _MatchTarget> priorByPhone,
    required Map<String, _MatchTarget> priorByName,
    required _ImportMatchStats stats,
  }) {
    final normalizedName = incoming.target.normalizedName;
    final matches = <String, DuplicateMatch>{};
    var truncated = false;
    void add(_MatchTarget target, DuplicateMatchReason reason, double score, [String? phone]) {
      if (matches.containsKey(target.key)) {
        return;
      }
      if (matches.length >= maxExactMatchesPerRow) {
        truncated = true;
        return;
      }
      matches[target.key] = target.match(reason, score, phone);
    }

    void exactBucket(List<_MatchTarget>? bucket, DuplicateMatchReason reason, [String? phone]) {
      if (bucket == null) {
        return;
      }
      if (bucket.length > maxExactMatchesPerRow) {
        truncated = true;
      }
      for (final target in bucket.take(maxExactMatchesPerRow)) {
        add(target, reason, reason == DuplicateMatchReason.exactE164 ? 1 : .9, phone);
      }
    }

    // Exact phone identity always outranks a name match, including intra-file
    // matches. Exact fan-out is bounded as well as fuzzy work: a shared office
    // number must not create N*M materialized matches.
    for (final phone in incoming.phones) {
      exactBucket(existing.byPhone[phone], DuplicateMatchReason.exactE164, phone);
      final prior = priorByPhone[phone];
      if (prior != null) {
        add(prior, DuplicateMatchReason.exactE164, 1, phone);
      }
    }
    if (normalizedName.isNotEmpty) {
      exactBucket(existing.byName[normalizedName], DuplicateMatchReason.exactNormalizedName);
      final prior = priorByName[normalizedName];
      if (prior != null) {
        add(prior, DuplicateMatchReason.exactNormalizedName, .9);
      }
    }
    void fuzzyBucket(_FuzzyBucket? bucket, String scope) {
      if (bucket == null) {
        return;
      }
      if (bucket.size > maxBucketSize) {
        stats.skippedBuckets.add('$scope:${_nameBucket(normalizedName)}');
        truncated = true;
        return;
      }
      var compared = 0;
      for (final target in bucket.targets) {
        if (target.isIntraFile && target.rowIndex >= incoming.target.rowIndex) {
          break;
        }
        if (matches.containsKey(target.key)) {
          continue;
        }
        // Half the per-row budget for each scope prevents a DB bucket from
        // starving intra-file hints. Unchecked tails only suggest post-import review.
        if (compared >= maxComparisonsPerRow ~/ 2) {
          truncated = true;
          break;
        }
        compared++;
        stats.comparisons++;
        final score = _nameSimilarity(normalizedName, target.normalizedName);
        if (score >= .72) {
          add(target, DuplicateMatchReason.similarName, score);
          if (target.isIntraFile) {
            break;
          }
        }
      }
    }

    // Preserve the numbered-export discipline: exact keys still match, but
    // generated numeric siblings are not treated as fuzzy duplicate names.
    if (normalizedName.isNotEmpty && !_containsDigit(normalizedName)) {
      final key = _nameBucket(normalizedName);
      fuzzyBucket(existing.byNameBucket[key], 'database');
      fuzzyBucket(fileBuckets[key], 'file');
    }
    final ordered = matches.values.toList(growable: false)
      ..sort((a, b) {
        final reason = _reasonRank(a.reason).compareTo(_reasonRank(b.reason));
        if (reason != 0) {
          return reason;
        }
        final confidence = b.confidenceScore.compareTo(a.confidenceScore);
        if (confidence != 0) {
          return confidence;
        }
        if (a.isIntraFile != b.isIntraFile) {
          return a.isIntraFile ? 1 : -1;
        }
        return (a.existingEntityId ?? a.matchedCandidateId ?? '').compareTo(
          b.existingEntityId ?? b.matchedCandidateId ?? '',
        );
      });
    return _RowMatches(ordered, truncated);
  }

  static String _nameBucket(String name) => name.length <= 2 ? name : name.substring(0, 2);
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
    final longest = a.length > b.length ? a.length : b.length;
    return 1 - _levenshtein(a, b) / longest;
  }

  static int _levenshtein(String a, String b) {
    final previous = List<int>.generate(b.length + 1, (index) => index);
    for (var i = 0; i < a.length; i++) {
      var diagonal = previous[0];
      previous[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final above = previous[j + 1];
        final deletion = above + 1;
        final insertion = previous[j] + 1;
        final substitution = diagonal + (a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1);
        final best = deletion < insertion ? deletion : insertion;
        previous[j + 1] = best < substitution ? best : substitution;
        diagonal = above;
      }
    }
    return previous.last;
  }
}

class _MatchTarget {
  final String id;
  final String displayName;
  final String normalizedName;
  final int rowIndex;

  const _MatchTarget({
    required this.id,
    required this.displayName,
    required this.normalizedName,
    this.rowIndex = -1,
  });

  bool get isIntraFile => rowIndex >= 0;
  String get key => '${isIntraFile ? 'file' : 'database'}:$id';

  DuplicateMatch match(DuplicateMatchReason reason, double score, String? phone) => DuplicateMatch(
    existingEntityId: isIntraFile ? null : id,
    matchedCandidateId: isIntraFile ? id : null,
    existingDisplayName: displayName,
    reason: reason,
    confidenceScore: score,
    matchingE164: phone,
  );
}

class _NormalizedImportRow {
  final ImportContactRow row;
  final _MatchTarget target;
  final Set<String> phones;

  // The rows API can supply a country-qualified identity even when the
  // source text is national. Require exact national digits and a plausible
  // foreign E.164, never a guessed local prefix or an unrelated stored key.
  static bool _eligible(ImportPhoneValue phone, PhoneIntelligenceEngine syntax, bool preNormalized) {
    if (!phone.isUsable) return false;
    final key = syntax.classify(phone.normalizedE164);
    if (!key.plausible) return false;
    final raw = syntax.classify(phone.rawNumber);
    if (raw.plausible) return true;
    if (!preNormalized || key.syntaxClass != PhoneSyntaxClass.plausibleInternational ||
        !RegExp(r'^\d{8,14}$').hasMatch(raw.sanitized)) {
      return false;
    }
    final codeLength = phone.normalizedE164.length - raw.sanitized.length - 1;
    return codeLength >= 1 && codeLength <= 3 && phone.normalizedE164.endsWith(raw.sanitized);
  }

  _NormalizedImportRow(this.row, this.target, PhoneIntelligenceEngine syntax, {required bool preNormalized})
    : phones = row.phones
          .where((phone) => _eligible(phone, syntax, preNormalized))
          .map((phone) => phone.normalizedE164)
          .where((phone) => phone.isNotEmpty)
          .toSet();
}

class _FuzzyBucket {
  final List<_MatchTarget> targets = <_MatchTarget>[];
  int size = 0;

  void add(_MatchTarget target) {
    size++;
    if (targets.length < ImportEngine.maxBucketSize) {
      targets.add(target);
    }
  }
}

class _DuplicateIndex {
  final byPhone = <String, List<_MatchTarget>>{};
  final byName = <String, List<_MatchTarget>>{};
  final byNameBucket = <String, _FuzzyBucket>{};

  void add(_MatchTarget target, Set<String> phones) {
    for (final phone in phones) {
      byPhone.putIfAbsent(phone, () => <_MatchTarget>[]).add(target);
    }
    final name = target.normalizedName;
    if (name.isNotEmpty) {
      byName.putIfAbsent(name, () => <_MatchTarget>[]).add(target);
      byNameBucket.putIfAbsent(ImportEngine._nameBucket(name), _FuzzyBucket.new).add(target);
    }
  }
}

class _ImportMatchStats {
  int comparisons = 0;
  final skippedBuckets = <String>{};
}

class _RowMatches {
  final List<DuplicateMatch> matches;
  final bool truncated;

  const _RowMatches(this.matches, this.truncated);
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
