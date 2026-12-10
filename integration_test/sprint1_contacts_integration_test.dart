import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tawasul_pro/core/storage/encrypted_database.dart';
import 'package:tawasul_pro/features/contacts/data/contacts_repository.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Sprint 0 and Sprint 1 encrypted persistence proof',
    (tester) async {
      await tester.pump();
      final database = EncryptedDatabase();
      EncryptedDatabase? reopenedDatabase;
      final token = DateTime.now().microsecondsSinceEpoch;
      final displayName = 'Sprint 1 contact $token';
      const originalPhone = '+967 777 123 456';
      const secondPhone = '+967 711 222 333';

      try {
        final path = await database.open();
        await database.writeProbe(value: 'android-sprint-0');
        expect(await database.readProbe(), 'android-sprint-0');
        expect(await database.hasEncryptedFileHeader(), isTrue);
        expect(await File(path).exists(), isTrue);

        final repository = ContactsRepository(database.database);
        final id = await repository.create(
          ContactDraft(
            displayName: displayName,
            organization: 'TAWASUL test record',
            category: 'work',
            phones: <ContactPhoneDraft>[
              ContactPhoneDraft(
                label: 'mobile',
                number: originalPhone,
                isPrimary: true,
              ),
              ContactPhoneDraft(label: 'office', number: secondPhone),
            ],
          ),
        );

        final created = await repository.findById(id);
        expect(created, isNotNull);
        expect(created!.displayName, displayName);
        expect(created.phones, hasLength(2));
        expect(created.primaryPhone, originalPhone);
        expect((await repository.search('777123')).single.id, id);

        await database.close();

        reopenedDatabase = EncryptedDatabase();
        final reopenedPath = await reopenedDatabase.open();
        expect(reopenedPath, path);
        expect(await reopenedDatabase.readProbe(), 'android-sprint-0');
        expect(await reopenedDatabase.hasEncryptedFileHeader(), isTrue);
        final reopenedRepository = ContactsRepository(reopenedDatabase.database);

        final persisted = await reopenedRepository.findById(id);
        expect(persisted, isNotNull);
        expect(persisted!.displayName, displayName);
        expect(persisted.phones.map((phone) => phone.number),
            containsAll(<String>[originalPhone, secondPhone]));

        await reopenedRepository.update(
          id,
          const ContactDraft(
            displayName: 'Sprint 1 contact updated',
            organization: 'TAWASUL updated',
            category: 'family',
            phones: <ContactPhoneDraft>[
              ContactPhoneDraft(label: 'mobile', number: '+967 700 999 888'),
            ],
          ),
        );
        final updated = await reopenedRepository.findById(id);
        expect(updated!.displayName, 'Sprint 1 contact updated');
        expect(updated.category, 'family');
        expect(updated.primaryPhone, '+967 700 999 888');

        final onDisk = await File(reopenedPath).readAsBytes();
        final decoded = utf8.decode(onDisk, allowMalformed: true);
        expect(decoded, isNot(contains('Sprint 1 contact updated')));
        expect(decoded, isNot(contains('+967 700 999 888')));
        expect(decoded.startsWith('SQLite format 3'), isFalse);

        await reopenedRepository.delete(id);
        expect(await reopenedRepository.findById(id), isNull);
      } finally {
        await reopenedDatabase?.close();
        await database.close();
      }
    },
  );
}
