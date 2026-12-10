import 'package:flutter_contacts/flutter_contacts.dart';

import '../domain/import_models.dart';

/// Android device contacts adapter. Permission is intentionally requested only
/// after the Arabic explanation dialog in ImportPage; this class never asks
/// for permission as a side effect of opening the app or database.
class DeviceContactsImporter {
  const DeviceContactsImporter();

  Future<List<DeviceContactInput>?> readContacts() async {
    final status = await FlutterContacts.permissions.request(PermissionType.read);
    if (status != PermissionStatus.granted && status != PermissionStatus.limited) {
      // `permanentlyDenied` and `restricted` are deliberately returned as null
      // as well. The page then keeps the database untouched and offers the
      // native app-settings action instead of retrying a permission dialog.
      return null;
    }
    final contacts = await FlutterContacts.getAll(
      properties: <ContactProperty>{
        ContactProperty.name,
        ContactProperty.phone,
        ContactProperty.organization,
        ContactProperty.note,
      },
    );
    return contacts
        .map(
          (contact) => DeviceContactInput(
            displayName: contact.displayName ?? '',
            givenName: contact.name?.first ?? '',
            familyName: contact.name?.last ?? '',
            organization: contact.organizations.isEmpty ? '' : contact.organizations.first.name ?? '',
            notes: contact.notes.map((note) => note.note).where((note) => note.isNotEmpty).join('\n'),
            phones: contact.phones
                .map(
                  (phone) => ImportPhoneInput(
                    number: phone.number,
                    label: phone.label.label.name == 'work' ? 'work' : 'mobile',
                  ),
                )
                .toList(growable: false),
          ),
        )
        .toList(growable: false);
  }
}
