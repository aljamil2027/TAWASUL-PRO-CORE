import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/phone/phone_number_normalizer.dart' as phone_normalizer;
import 'package:tawasul_pro/features/contacts/domain/contact.dart';

void main() {
  test('normalizes phone numbers for search without changing display text', () {
    const phone = ContactPhone(label: 'mobile', number: '+967 777 123 456');

    expect(phone.number, '+967 777 123 456');
    expect(phone.normalizedNumber, '+967777123456');
    expect(phone_normalizer.normalizePhoneNumber('(02) 555-0100'), '+96725550100');
  });

  test('contact draft keeps multiple phone numbers and identity metadata', () {
    const draft = ContactDraft(
      displayName: 'ليان',
      organization: 'TAWASUL',
      category: 'عمل',
      tagNames: <String>['العملاء'],
      lifeDomainNames: <String>['work'],
      phones: <ContactPhoneDraft>[
        ContactPhoneDraft(number: '111', isPrimary: true),
        ContactPhoneDraft(label: 'work', number: '222'),
      ],
    );

    expect(draft.phones, hasLength(2));
    expect(draft.category, 'عمل');
    expect(draft.toEntityDraft().tagNames, contains('عمل'));
    expect(draft.phones.last.label, 'work');
  });
}
