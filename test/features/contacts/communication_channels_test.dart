import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/features/contacts/data/communication_launcher.dart';
import 'package:tawasul_pro/features/contacts/data/contacts_repository.dart';
import 'package:tawasul_pro/features/contacts/domain/communication_channels.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';

class _FakeBridge implements CommunicationBridge {
  bool available = true;
  bool opened = true;
  String? target;
  @override
  Future<bool> isAvailable(CommunicationChannel channel) async => available;
  @override
  Future<bool> open(CommunicationChannel channel, String uri) async {
    target = uri;
    return opened;
  }
}

void main() {
  setUpAll(sqfliteFfiInit);
  const valid = Contact(id: 'one', displayName: 'اختبار', phones: [
    ContactPhone(label: 'mobile', number: '+201118847953', isPrimary: true),
  ], website: 'https://signal.me/#eu/Abc_12-Z');

  test('documented phone links and saved Signal username links', () {
    expect(CommunicationUris.build(CommunicationChannel.call, valid).toString(), 'tel:+201118847953');
    expect(CommunicationUris.build(CommunicationChannel.sms, valid).toString(), 'smsto:+201118847953');
    expect(CommunicationUris.build(CommunicationChannel.whatsapp, valid).toString(), 'https://wa.me/201118847953');
    expect(CommunicationUris.build(CommunicationChannel.telegram, valid).toString(), 'https://t.me/+201118847953');
    expect(CommunicationUris.savedSignalUsernameUrl(valid.website), valid.website);
    expect(CommunicationUris.build(CommunicationChannel.signal, valid), Uri.parse(valid.website));
    final localPhone = Contact(id: 'local', displayName: 'محلي', phones: const [
      ContactPhone(label: 'mobile', number: '777123456', isPrimary: true),
    ]);
    expect(CommunicationUris.build(CommunicationChannel.signal, localPhone).toString(),
        'https://signal.me/#p/+967777123456');
    final internationalPhone = Contact(id: 'intl', displayName: 'دولي', phones: const [
      ContactPhone(label: 'mobile', number: '+12025550123', isPrimary: true),
    ]);
    expect(CommunicationUris.build(CommunicationChannel.signal, internationalPhone).toString(),
        'https://signal.me/#p/+12025550123');
    expect(CommunicationUris.savedSignalUsernameUrl('https://signal.me/opaque'), 'https://signal.me/opaque');
    expect(CommunicationUris.savedSignalUsernameUrl('https://signal.me/#arbitrary'), 'https://signal.me/#arbitrary');
    for (final value in <String>[
      '', 'https://signal.me/#p/+201118847953', 'https://signal.me.evil/#eu/abc',
      'http://signal.me/#eu/abc', 'https://signal.me:443/#eu/abc',
      'https://signal.me/', 'https://user@signal.me/#eu/abc',
    ]) {
      expect(CommunicationUris.savedSignalUsernameUrl(value), isNull, reason: value);
    }
  });

  test('only an active plausible primary number is eligible', () {
    for (final phone in <ContactPhone>[
      const ContactPhone(label: '', number: '+201118847953'),
      const ContactPhone(label: '', number: '+201118847953', isPrimary: true, isActive: false),
      const ContactPhone(label: '', number: '+201118847953', isPrimary: true, status: PhoneStatus.inactive),
      const ContactPhone(label: '', number: '*123#', isPrimary: true),
      const ContactPhone(label: '', number: '123', isPrimary: true),
    ]) {
      final contact = Contact(id: 'two', displayName: 'اختبار', phones: [phone]);
      for (final channel in CommunicationChannel.values.where((channel) => channel != CommunicationChannel.signal)) {
        expect(CommunicationUris.build(channel, contact), isNull);
      }
    }
    expect(CommunicationUris.build(CommunicationChannel.call, valid), isNotNull);
    expect(CommunicationChannel.values.map((channel) => channel.openedTitle), everyElement(startsWith('فُتح')));
    expect(CommunicationUris.launchDescription, 'فتح قناة التواصل بطلب المستخدم.');
  });
  test('only successful launches append Arabic launch events without updating contacts', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: DatabaseSchema.version,
        onCreate: DatabaseSchema.create, onUpgrade: DatabaseSchema.upgrade));
    try {
      await db.insert('entities', <String, Object?>{
        'id': 'one', 'entity_type': 'person', 'display_name': 'اختبار',
        'search_normalized': 'اختبار', 'trust_level': 'unknown', 'is_archived': 0,
        'created_at_utc': '2026-01-01T00:00:00Z', 'updated_at_utc': '2026-01-01T00:00:00Z',
      });
      final before = (await db.query('entities', where: 'id = ?', whereArgs: ['one'])).single;
      final bridge = _FakeBridge();
      final launcher = CommunicationLauncher(bridge: bridge, repository: ContactsRepository(db));
      for (final channel in CommunicationChannel.values) {
        expect(await launcher.launch(channel, valid), ChannelLaunchResult.opened);
        if (channel == CommunicationChannel.signal) expect(bridge.target, valid.website);
      }
      final after = (await db.query('entities', where: 'id = ?', whereArgs: ['one'])).single;
      expect(after, before, reason: 'opening external applications must not update the entity');
      final events = await db.query('timeline_events', where: 'entity_id = ?', whereArgs: ['one']);
      expect(events, hasLength(5));
      for (final channel in CommunicationChannel.values) {
        final event = events.singleWhere((row) => row['event_type'] == 'communication_${channel.name}');
        expect(event['title'], channel.openedTitle);
        expect(event['description'], CommunicationUris.launchDescription);
        expect(event['title'], isNot(contains('أُرسلت')));
      }
      bridge.available = false;
      expect(await launcher.launch(CommunicationChannel.call, valid), ChannelLaunchResult.unavailable);
      bridge.available = true;
      bridge.opened = false;
      expect(await launcher.launch(CommunicationChannel.call, valid), ChannelLaunchResult.failed);
      expect(await db.query('timeline_events', where: 'entity_id = ?', whereArgs: ['one']), hasLength(5));
      Uri? fallbackTarget;
      final browserLauncher = CommunicationLauncher(
        bridge: bridge,
        repository: ContactsRepository(db),
        signalBrowserFallback: (uri) async {
          fallbackTarget = uri;
          return true;
        },
      );
      bridge.available = false;
      expect(await browserLauncher.launch(CommunicationChannel.signal, valid), ChannelLaunchResult.opened);
      expect(fallbackTarget.toString(), valid.website);
      final signalEvents = (await db.query('timeline_events', where: 'entity_id = ?', whereArgs: ['one']))
          .where((row) => row['event_type'] == 'communication_signal').toList();
      expect(signalEvents, hasLength(2));
      expect(signalEvents.last['title'], 'فُتح سيجنال');
      expect(signalEvents.last['description'], 'فتح قناة التواصل بطلب المستخدم.');
      // ignore: avoid_print
      print('PR8_TEST_PASS channels_uri_and_logging');
      // ignore: avoid_print
      print('PR9_TEST_PASS signal_phone_link_fallback');
    } finally {
      await db.close();
    }
  });

}
