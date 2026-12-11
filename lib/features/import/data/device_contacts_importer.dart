import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';

import '../domain/import_models.dart';

/// Result of the native READ_CONTACTS request. `unavailable` means the host
/// has not installed the Kotlin channel, so the already-locked plugin can be
/// used as a compatibility fallback without adding a dependency.
enum DeviceContactsPermissionStatus { granted, denied, permanentlyDenied, unavailable }

extension DeviceContactsPermissionStatusWire on DeviceContactsPermissionStatus {
  static DeviceContactsPermissionStatus fromWire(String? value) => switch (value) {
        'granted' => DeviceContactsPermissionStatus.granted,
        'denied' => DeviceContactsPermissionStatus.denied,
        'permanently_denied' => DeviceContactsPermissionStatus.permanentlyDenied,
        _ => DeviceContactsPermissionStatus.unavailable,
      };
}

/// Testable boundary around the Android MethodChannel. A fake can supply the
/// same JSON-like payloads as `ContactsContract` without a device.
abstract class DeviceContactsChannel {
  Future<DeviceContactsPermissionStatus> requestPermission();

  Future<List<Map<String, Object?>>> readContacts();
}

class MethodChannelDeviceContactsChannel implements DeviceContactsChannel {
  static const String channelName = 'com.tawasulpro/device_contacts';
  static const MethodChannel defaultChannel = MethodChannel(channelName);

  final MethodChannel channel;

  const MethodChannelDeviceContactsChannel({this.channel = defaultChannel});

  @override
  Future<DeviceContactsPermissionStatus> requestPermission() async {
    try {
      final status = await channel.invokeMethod<String>('requestPermission');
      return DeviceContactsPermissionStatusWire.fromWire(status);
    } on MissingPluginException {
      return DeviceContactsPermissionStatus.unavailable;
    } on PlatformException {
      return DeviceContactsPermissionStatus.unavailable;
    }
  }

  @override
  Future<List<Map<String, Object?>>> readContacts() async {
    final response = await channel.invokeMethod<List<dynamic>>('getContacts');
    if (response == null) {
      return <Map<String, Object?>>[];
    }
    return response
        .whereType<Map<dynamic, dynamic>>()
        .map(
          (entry) => entry.map(
            (key, value) => MapEntry<String, Object?>(key.toString(), value),
          ),
        )
        .toList(growable: false);
  }
}

/// Android device contacts adapter. Permission is intentionally requested only
/// after the Arabic explanation dialog in ImportPage; this class never asks
/// for permission as a side effect of opening the app or database.
class DeviceContactsImporter {
  final DeviceContactsChannel? _channelOverride;

  const DeviceContactsImporter({DeviceContactsChannel? channel})
      : _channelOverride = channel;

  DeviceContactsChannel get _channel =>
      _channelOverride ?? const MethodChannelDeviceContactsChannel();

  Future<List<DeviceContactInput>?> readContacts() async {
    final bridge = _channel;
    final status = await bridge.requestPermission();
    if (status == DeviceContactsPermissionStatus.granted) {
      try {
        final payload = await bridge.readContacts();
        return payload.map(_contactFromPayload).toList(growable: false);
      } on MissingPluginException {
        return _readContactsViaPlugin();
      } on PlatformException catch (error) {
        if (error.code == 'PERMISSION_DENIED') {
          return null;
        }
        rethrow;
      }
    }
    if (status == DeviceContactsPermissionStatus.unavailable) {
      return _readContactsViaPlugin();
    }
    return null;
  }

  DeviceContactInput _contactFromPayload(Map<String, Object?> payload) {
    final rawPhones = payload['phones'];
    final phones = rawPhones is List
        ? rawPhones
            .whereType<Map<dynamic, dynamic>>()
            .map((entry) {
              final phone = entry.map(
                (key, value) => MapEntry<String, Object?>(key.toString(), value),
              );
              return ImportPhoneInput(
                number: phone['number'] as String? ?? '',
                label: phone['label'] as String? ?? 'mobile',
              );
            })
            .where((phone) => phone.number.trim().isNotEmpty)
            .toList(growable: false)
        : <ImportPhoneInput>[];
    return DeviceContactInput(
      displayName: payload['displayName'] as String? ?? '',
      phones: phones,
    );
  }

  Future<List<DeviceContactInput>?> _readContactsViaPlugin() async {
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
