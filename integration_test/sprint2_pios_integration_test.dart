import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/identity/identity_repository.dart';
import 'package:tawasul_pro/core/phone/phone_number_normalizer.dart' as phone_normalizer;
import 'package:tawasul_pro/core/security/key_material.dart';
import 'package:tawasul_pro/core/storage/database_schema.dart';
import 'package:tawasul_pro/core/storage/encrypted_database.dart';
import 'package:tawasul_pro/features/contacts/data/contacts_repository.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '✅ Sprint 2 PIOS SQLCipher migration, FTS5, history, and identity proof',
    (tester) async {
      await tester.pump();
      final testKey = KeyMaterial.generateEncoded();
      final database = EncryptedDatabase();
      final legacyPath = path.join(
        await sqlcipher.getDatabasesPath(),
        'tawasul_sprint2_migration.sqlite',
      );
      final legacyFile = File(legacyPath);
      await legacyFile.delete().catchError((_) => legacyFile);

      sqlcipher.Database? migrated;
      try {
        // Construct a real v1 SQLCipher database with complete legacy data.
        final legacy = await sqlcipher.openDatabase(
          legacyPath,
          password: testKey,
          version: DatabaseSchema.legacyContactsSchemaVersion,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, version) => DatabaseSchema.createLegacyV1(db),
        );
        final createdAt = DateTime.utc(2024, 1, 2, 3, 4, 5).toIso8601String();
        final contactId = await legacy.insert('contacts', <String, Object?>{
          'display_name': 'أحمد',
          'given_name': 'أحمد',
          'family_name': 'صالح',
          'organization': 'مكتبة النور',
          'category': 'العملاء',
          'notes': 'مكتبة موثوقة',
          'created_at': createdAt,
          'updated_at': createdAt,
        });
        await legacy.insert('contact_phones', <String, Object?>{
          'contact_id': contactId,
          'label': 'mobile',
          'phone_number': '٠٧٧٧ ١٢٣ ٤٥٦',
          'normalized_number': '0777123456',
          'is_primary': 1,
          'position': 0,
        });
        await legacy.close();

        // Reopening at the new SQLite version executes the atomic v1 -> v2
        // copy/rename migration on the actual SQLCipher implementation.
        migrated = await sqlcipher.openDatabase(
          legacyPath,
          password: testKey,
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: DatabaseSchema.upgrade,
        );
        final migratedEntities = await migrated.query('entities');
        expect(migratedEntities, hasLength(1));
        expect(migratedEntities.single['display_name'], 'أحمد');
        final legacyTableRows = await migrated.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'contacts'",
        );
        expect(legacyTableRows, isEmpty);
        final migratedTags = await migrated.rawQuery(
          '''SELECT tags.name FROM tags INNER JOIN entity_tags ON entity_tags.tag_id = tags.id''',
        );
        expect(migratedTags.map((row) => row['name']), contains('العملاء'));
        final migratedPhones = await migrated.query('entity_phones');
        expect(migratedPhones.single['raw_number'], '٠٧٧٧ ١٢٣ ٤٥٦');
        expect(migratedPhones.single['normalized_e164'], '+967777123456');

        final ftsRows = await migrated.rawQuery(
          "SELECT name, type FROM sqlite_master WHERE name = 'entities_fts'",
        );
        final fts5Supported = ftsRows.isNotEmpty;
        // The schema reports the result explicitly in the CI proof log. Both
        // branches are valid: FTS5 is preferred, indexed normalized fallback
        // is the official path when the SQLCipher binary omits FTS5.
        // ignore: avoid_print
        print('FTS5 support on Android SQLCipher: $fts5Supported');
        if (fts5Supported) {
          final ftsMatch = await migrated.rawQuery(
            'SELECT entity_id FROM entities_fts WHERE entities_fts MATCH ?',
            <Object?>['"احمد"'],
          );
          expect(ftsMatch, isNotEmpty);
        } else {
          expect(await migrated.query('entities_search_index'), isNotEmpty);
        }

        final repository = IdentityRepository(migrated);
        final arabicSearch = await repository.search('احمد');
        expect(arabicSearch.map((item) => item.displayName), contains('أحمد'));
        final librarySearch = await repository.search('مكتبه');
        expect(librarySearch.map((item) => item.displayName), contains('أحمد'));

        final firstId = migratedEntities.single['id'] as String;
        final secondId = await repository.create(
          const EntityDraft(displayName: 'سارة'),
        );
        final first = await repository.findById(firstId);
        expect(first, isNotNull);
        final phoneId = first!.phones.single.id;
        await repository.transferPhone(
          phoneId: phoneId,
          toEntityId: secondId,
          reason: 'اختبار نقل الملكية بعد تأكيد المستخدم',
        );
        final ownership = (await repository.ownershipHistoryFor(secondId)).single;
        expect(ownership.changeType, PhoneChangeType.ownershipTransfer);
        expect(ownership.occurredAtUtc, isNotEmpty);
        expect(ownership.recordedAtUtc, isNotEmpty);

        await migrated.close();
        migrated = await sqlcipher.openDatabase(
          legacyPath,
          password: testKey,
          version: DatabaseSchema.version,
          onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: DatabaseSchema.upgrade,
        );
        final reopenedRepository = IdentityRepository(migrated);
        expect(await reopenedRepository.timelineFor(secondId), isNotEmpty);
        expect(await reopenedRepository.ownershipHistoryFor(secondId), isNotEmpty);
        expect(
          (await migrated.query('entity_phones', where: 'entity_id = ?', whereArgs: <Object?>[secondId]))
              .single['normalized_e164'],
          phone_normalizer.normalizePhoneNumber('٠٧٧٧ ١٢٣ ٤٥٦'),
        );

        // Keep the real app database smoke signal in this same Android proof.
        final appPath = await database.open();
        await database.writeProbe(value: 'sprint-2-pios-ok');
        expect(await database.readProbe(), 'sprint-2-pios-ok');
        expect(await database.hasEncryptedFileHeader(), isTrue);
        final onDisk = await File(appPath).readAsBytes();
        expect(utf8.decode(onDisk, allowMalformed: true), isNot(contains('sprint-2-pios-ok')));
      } finally {
        await migrated?.close();
        await database.close();
        await legacyFile.delete().catchError((_) => legacyFile);
      }
    },
  );

  testWidgets('legacy contact facade still exposes the hybrid identity API', (tester) async {
    await tester.pump();
    final database = EncryptedDatabase();
    try {
      await database.open();
      final contacts = ContactsRepository(database.database);
      final id = await contacts.create(
        const ContactDraft(
          displayName: 'ليان',
          category: 'الأصدقاء',
          phones: <ContactPhoneDraft>[
            ContactPhoneDraft(number: '٧٧٧ ١١١ ٢٢٢', isPrimary: true),
          ],
        ),
      );
      final result = await contacts.findById(id);
      expect(result?.displayName, 'ليان');
      expect(result?.primaryPhone, '٧٧٧ ١١١ ٢٢٢');
      expect(result?.tagNames, contains('الأصدقاء'));
      await contacts.archive(id);
      final archived = await contacts.findById(id);
      expect(archived?.isArchived, isTrue);
    } finally {
      await database.close();
    }
  });
}
