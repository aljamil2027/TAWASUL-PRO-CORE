import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/features/import/data/app_settings_launcher.dart';
import 'package:tawasul_pro/features/import/data/device_contacts_importer.dart';
import 'package:tawasul_pro/features/import/data/import_parsers.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      MethodChannelDeviceContactsChannel.defaultChannel,
      null,
    );
  });

  void installNativeHandler({
    required String permission,
    Object? contacts,
    PlatformException? queryError,
  }) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      MethodChannelDeviceContactsChannel.defaultChannel,
      (call) async {
        switch (call.method) {
          case 'requestPermission':
            return permission;
          case 'getContacts':
            if (queryError != null) {
              throw queryError;
            }
            return contacts;
          default:
            throw MissingPluginException('Unexpected method: ${call.method}');
        }
      },
    );
  }

  test('granted native channel feeds ContactsContract rows into Dart normalization', () async {
    installNativeHandler(
      permission: 'granted',
      contacts: <Map<String, Object?>>[
        <String, Object?>{
          'displayName': 'أحمد Device',
          'phones': <Map<String, Object?>>[
            <String, Object?>{'number': '0777 123 456', 'label': 'mobile'},
            <String, Object?>{'number': '+967770000111', 'label': 'work'},
          ],
        },
      ],
    );

    final contacts = await const DeviceContactsImporter().readContacts();
    expect(contacts, isNotNull);
    final result = contacts!;
    expect(result, hasLength(1));
    expect(result.single.displayName, 'أحمد Device');
    expect(result.single.phones, hasLength(2));
    expect(result.single.phones.first.label, 'mobile');
    expect(result.single.phones.last.label, 'work');
    final normalized = ImportParsers.phoneValue(
      result.single.phones.first.number,
      defaultCountryCode: '+967',
    );
    expect(normalized.normalizedE164, '+967777123456');
    expect(normalized.isIncomplete, isFalse);
  });

  test('permanently denied READ_CONTACTS returns null without querying contacts', () async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      MethodChannelDeviceContactsChannel.defaultChannel,
      (call) async {
        calls.add(call.method);
        if (call.method == 'getContacts') {
          throw StateError('ContactsContract must not be queried after denial.');
        }
        return 'permanently_denied';
      },
    );

    final contacts = await const DeviceContactsImporter().readContacts();
    expect(contacts, isNull);
    expect(calls, <String>['requestPermission']);
    expect(await AppSettingsLauncher.open(), isFalse);
  });

  test('a PERMISSION_DENIED query error is handled as a denial', () async {
    installNativeHandler(
      permission: 'granted',
      queryError: PlatformException(
        code: 'PERMISSION_DENIED',
        message: 'READ_CONTACTS revoked',
      ),
    );

    final contacts = await const DeviceContactsImporter().readContacts();
    expect(contacts, isNull);
  });
}
