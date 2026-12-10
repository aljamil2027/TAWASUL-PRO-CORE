import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/text/arabic_text_normalizer.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';

void main() {
  test('parses vCard versions, Arabic UTF-8, quoted-printable, and many phones', () {
    const vcf = '''BEGIN:VCARD
VERSION:2.1
FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=D8=A3=D8=AD=D9=85=D8=AF =D8=B5=D8=A7=D9=84=D8=AD
TEL;TYPE=CELL:00967777123456
TEL;TYPE=WORK:0777123456
ORG:مؤسسة النور
NOTE;CHARSET=UTF-8:ملاحظة عربية
END:VCARD
BEGIN:VCARD
VERSION:4.0
N:سعيد;علي;;;
TEL;TYPE=home:+96771111222
END:VCARD''';

    final rows = ImportParsers.parseVcf(vcf);
    expect(rows, hasLength(2));
    expect(rows.first.displayName, 'أحمد صالح');
    expect(rows.first.organization, 'مؤسسة النور');
    expect(rows.first.notes, 'ملاحظة عربية');
    expect(rows.first.phones.map((phone) => phone.normalizedE164), contains('+967777123456'));
    expect(rows.first.phones, hasLength(2));
    expect(rows.first.phones.last.label, 'work');
    expect(rows.last.displayName, 'علي سعيد');
  });

  test('parses CSV BOM, semicolon separators, quoted cells, and auto-maps fields', () {
    const csv = '\uFEFFالاسم;الهاتف;هاتف العمل;الجهة;ملاحظات\n'
        'إِبْرَاهِيم;0777 123 456;00967 71 222 333;شركة النور;"عميل؛ مهم"\n';
    final rows = ImportParsers.parseCsv(csv);
    expect(rows, hasLength(1));
    expect(ArabicTextNormalizer.normalize(rows.single.displayName), 'ابراهيم');
    expect(rows.single.phones, hasLength(2));
    expect(rows.single.phones.first.normalizedE164, '+967777123456');
    expect(rows.single.phones.last.normalizedE164, '+96771222333');
    expect(rows.single.organization, 'شركة النور');
    expect(rows.single.notes, 'عميل؛ مهم');
  });

  test('manual CSV mapping overrides automatic header mapping', () {
    final rows = ImportParsers.parseCsv(
      'column_a,column_b,column_c\n0777123456,مريم,مدرسة',
      manualMapping: <String, int>{
        'displayName': 1,
        'phone': 0,
        'organization': 2,
      },
    );
    expect(rows.single.displayName, 'مريم');
    expect(rows.single.organization, 'مدرسة');
    expect(rows.single.phones.single.normalizedE164, '+967777123456');
  });

  test('reads the first XLSX worksheet and shared strings', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string(
        'xl/sharedStrings.xml',
        '<sst><si><t>الاسم</t></si><si><t>الهاتف</t></si><si><t>ليلى</t></si></sst>',
      ))
      ..addFile(ArchiveFile.string(
        'xl/worksheets/sheet1.xml',
        '<worksheet><sheetData>'
            '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
            '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2"><v>0777123456</v></c></row>'
            '</sheetData></worksheet>',
      ));
    final bytes = ZipEncoder().encode(archive);
    expect(bytes, isNotNull);
    final rows = ImportParsers.parseXlsx(bytes!);
    expect(rows, hasLength(1));
    expect(rows.single.displayName, 'ليلى');
    expect(rows.single.phones.single.normalizedE164, '+967777123456');
  });

  test('quoted printable decoder handles UTF-8 bytes without network or platform state', () {
    const vcf = 'BEGIN:VCARD\nVERSION:3.0\n'
        'FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=D9=85=D8=B1=D9=8A=D9=85\n'
        'TEL:+96771111222\nEND:VCARD';
    final row = ImportParsers.parseVcf(utf8.decode(utf8.encode(vcf))).single;
    expect(row.displayName, 'مريم');
  });

  test('supports Android item1 TEL, folded lines, and service-code classification', () {
    const vcf = '''BEGIN:VCARD
VERSION:3.0
FN:أحمد
 صالح
item1.TEL;TYPE=CELL;PREF=1:0777 123 456
item2.TEL;waid=967777654321:+967777654321
END:VCARD
BEGIN:VCARD
VERSION:3.0
FN:خدمة الرصيد
TEL;TYPE=CELL:*122#
END:VCARD
BEGIN:VCARD
VERSION:3.0
FN:بدون هاتف
END:VCARD
BEGIN:VCARD
VERSION:3.0
FN:رقم ناقص
TEL:0777
END:VCARD''';
    final rows = ImportParsers.parseVcf(vcf);
    expect(rows, hasLength(4));
    expect(rows.first.phones, hasLength(2));
    expect(rows.first.phones.first.normalizedE164, '+967777123456');
    expect(rows.first.phones[1].normalizedE164, '+967777654321');
    expect(rows[1].phones.single.isServiceCode, isTrue);
    expect(rows[1].phones.single.isIncomplete, isFalse);
    expect(rows[2].phones, isEmpty);
    expect(rows[3].phones.single.isIncomplete, isTrue);
    expect(rows[3].phones.single.incompleteReason, contains('أرقام'));
  });
}
