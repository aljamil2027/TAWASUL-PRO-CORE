import 'dart:convert';

import 'package:tawasul_pro/features/import/domain/import_models.dart';

const _letters = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي';
const _commonNames = <String>[
  'محمد',
  'عبدالله',
  'أحمد',
  'محمود',
  'علي',
  'حسن',
  'حسين',
  'إبراهيم',
  'يوسف',
  'عمر',
  'خالد',
  'مصطفى',
  'ياسر',
  'سعيد',
  'عبد الرحمن',
  'فاطمة',
  'مريم',
  'عائشة',
  'سارة',
  'نورة',
];

String _word(int value) {
  final buffer = StringBuffer();
  do {
    buffer.write(_letters[value % _letters.length]);
    value ~/= _letters.length;
  } while (value > 0);
  return buffer.toString().padRight(3, 'ا');
}

/// No numeric-name shortcut: 40% share the twenty common Arabic first names,
/// with enough common two-character prefixes to exceed the 150-member cap.
/// Every synthetic row has a distinct usable phone; no real contact data.
List<DeviceContactInput> importFirstSkewedContacts(
  int count,
) => List<DeviceContactInput>.generate(count, (index) {
  final first = index < count * 2 ~/ 5
      ? _commonNames[index % _commonNames.length]
      : '${_letters[(index ~/ _letters.length) % _letters.length]}${_letters[index % _letters.length]}يان';
  return DeviceContactInput(
    displayName: '$first الصالحي ${_word(index)}',
    phones: <ImportPhoneInput>[
      ImportPhoneInput(number: '+96777${index.toString().padLeft(7, '0')}'),
    ],
  );
});

List<int> importFirstVcfBytes(List<DeviceContactInput> contacts) {
  final vcf = StringBuffer();
  for (final contact in contacts) {
    vcf.writeln('BEGIN:VCARD');
    vcf.writeln('VERSION:3.0');
    vcf.writeln('FN:${contact.displayName}');
    vcf.writeln('TEL;TYPE=CELL:${contact.phones.single.number}');
    vcf.writeln('END:VCARD');
  }
  return utf8.encode(vcf.toString());
}
