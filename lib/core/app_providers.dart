import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/contacts/data/contacts_repository.dart';
import '../features/contacts/domain/contact.dart';
import '../features/import/data/import_repository.dart';
import '../features/import/domain/import_models.dart';
import 'identity/identity_models.dart';
import 'settings/app_settings_repository.dart';
import 'storage/encrypted_database.dart';

final encryptedDatabaseProvider = FutureProvider<EncryptedDatabase>((ref) async {
  final database = EncryptedDatabase();
  await database.open();
  ref.onDispose(() {
    database.close();
  });
  return database;
});

final appSettingsRepositoryProvider = FutureProvider<AppSettingsRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  return AppSettingsRepository(database.database);
});

final defaultCountryCodeProvider = FutureProvider<String>((ref) async {
  final settings = await ref.watch(appSettingsRepositoryProvider.future);
  return settings.defaultCountryCode();
});

final contactsRepositoryProvider = FutureProvider<ContactsRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  final defaultCountryCode = await ref.watch(defaultCountryCodeProvider.future);
  return ContactsRepository(
    database.database,
    defaultCountryCode: defaultCountryCode,
  );
});

final importRepositoryProvider = FutureProvider<ImportRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  final defaultCountryCode = await ref.watch(defaultCountryCodeProvider.future);
  return ImportRepository(
    database.database,
    defaultCountryCode: defaultCountryCode,
  );
});

final importJobsProvider = FutureProvider.autoDispose<List<ImportJobRecord>>((ref) async {
  final repository = await ref.watch(importRepositoryProvider.future);
  return repository.listJobs();
});

final pendingDuplicateCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final repository = await ref.watch(importRepositoryProvider.future);
  return repository.pendingDuplicateCount();
});

final contactsProvider = FutureProvider.autoDispose.family<List<Contact>, String>(
  (ref, query) async {
    final repository = await ref.watch(contactsRepositoryProvider.future);
    return repository.search(query);
  },
);

final archivedContactsProvider = FutureProvider.autoDispose<List<Contact>>((ref) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.search('', includeArchived: true).then(
        (items) => items.where((item) => item.isArchived).toList(growable: false),
      );
});

final tagsProvider = FutureProvider<List<TagRecord>>((ref) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.listTags();
});

final lifeDomainsProvider = FutureProvider<List<LifeDomainRecord>>((ref) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.listLifeDomains();
});

final timelineEventsProvider = FutureProvider.autoDispose((ref) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.timelineAll();
});

final timelineForEntityProvider = FutureProvider.autoDispose.family((ref, String entityId) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.timelineFor(entityId);
});

final ownershipHistoryProvider = FutureProvider.autoDispose.family((ref, String entityId) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.ownershipHistoryFor(entityId);
});
