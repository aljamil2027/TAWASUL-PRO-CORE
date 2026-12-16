import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/classification/data/classification_repository.dart';
import '../features/classification/data/classification_rules_repository.dart';
import '../features/classification/domain/classification_models.dart';
import '../features/classification/domain/classification_rule_engine.dart';
import '../features/contacts/data/contacts_repository.dart';
import '../features/contacts/data/duplicate_intelligence_repository.dart';
import '../features/contacts/domain/contact.dart';
import '../features/import/data/import_repository.dart';
import '../features/import/domain/import_models.dart';
import '../features/triage/data/number_triage_repository.dart';
import '../features/triage/data/phone_sorting_repository.dart';
import '../features/triage/domain/phone_sorting_models.dart';
import '../features/triage/domain/triage_models.dart';
import 'dashboard/dashboard_decision_counts.dart';
import 'identity/identity_models.dart';
import 'settings/app_settings_repository.dart';
import 'startup/startup_failure.dart';
import 'storage/encrypted_database.dart';

final encryptedDatabaseFactoryProvider = Provider<EncryptedDatabase Function()>(
  (ref) => EncryptedDatabase.new,
);

final encryptedDatabaseProvider = FutureProvider<EncryptedDatabase>(
  (ref) async {
    final database = ref.watch(encryptedDatabaseFactoryProvider)();
    var disposed = false;
    ref.onDispose(() {
      disposed = true;
      unawaited(_closeDatabaseQuietly(database));
    });
    try {
      await database.open();
    } catch (_) {
      await _closeDatabaseQuietly(database);
      rethrow;
    }
    if (disposed) {
      await _closeDatabaseQuietly(database);
    }
    return database;
  },
  retry: noStartupRetry,
);

Future<void> _closeDatabaseQuietly(EncryptedDatabase database) async {
  try {
    await database.close();
  } catch (_) {
    // Best-effort cleanup so close failures never mask the startup failure.
  }
}

final appSettingsRepositoryProvider = FutureProvider<AppSettingsRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  return AppSettingsRepository(database.database);
});

final defaultCountryCodeProvider = FutureProvider<String>((ref) async {
  final settings = await ref.watch(appSettingsRepositoryProvider.future);
  return settings.defaultCountryCode();
});

final duplicateIntelligenceRepositoryProvider =
    FutureProvider<DuplicateIntelligenceRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  return DuplicateIntelligenceRepository(database.database);
});

final duplicateReviewSnapshotProvider = FutureProvider.autoDispose((ref) async {
  final repository = await ref.watch(duplicateIntelligenceRepositoryProvider.future);
  return repository.analyze();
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

final numberTriageRepositoryProvider = FutureProvider<NumberTriageRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  final defaultCountryCode = await ref.watch(defaultCountryCodeProvider.future);
  return SqlcipherNumberTriageRepository(
    database.database,
    defaultCountryCode: defaultCountryCode,
  );
});

final triageItemsProvider = FutureProvider.autoDispose
    .family<List<NumberTriageItem>, TriageIssueFilter>((ref, filter) async {
  final repository = await ref.watch(numberTriageRepositoryProvider.future);
  return repository.list(filter);
});

final phoneSortingRepositoryProvider = FutureProvider<PhoneSortingRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  final countryCode = await ref.watch(defaultCountryCodeProvider.future);
  return PhoneSortingRepository(database.database, defaultCountryCode: countryCode);
});

final phoneSortingRowsProvider = FutureProvider.autoDispose
    .family((ref, PhoneSortingFilter filter) async {
  final repository = await ref.watch(phoneSortingRepositoryProvider.future);
  return repository.list(filter: filter);
});

final phoneSortingCountsProvider = FutureProvider.autoDispose((ref) async {
  final repository = await ref.watch(phoneSortingRepositoryProvider.future);
  return repository.counts();
});

final classificationRepositoryProvider = FutureProvider<ClassificationRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  final defaultCountryCode = await ref.watch(defaultCountryCodeProvider.future);
  return SqlcipherClassificationRepository(
    database.database,
    defaultCountryCode: defaultCountryCode,
  );
});

final classificationRulesRepositoryProvider = FutureProvider<ClassificationRulesRepository>((ref) async {
  final database = await ref.watch(encryptedDatabaseProvider.future);
  final categories = await ref.watch(classificationRepositoryProvider.future);
  return ClassificationRulesRepository(database: database.database, categories: categories);
});

final classificationRulesListProvider = FutureProvider.autoDispose<List<ClassificationRuleDto>>((ref) async {
  final repository = await ref.watch(classificationRulesRepositoryProvider.future);
  return repository.listRules();
});

final classificationScanProvider = FutureProvider.autoDispose((ref) async {
  final repository = await ref.watch(classificationRulesRepositoryProvider.future);
  return repository.scan();
});

final categoryAdoptionSummaryProvider = FutureProvider.autoDispose<Map<String, int>?>((ref) async {
  final db = await ref.watch(encryptedDatabaseProvider.future);
  final rows = await db.database.query(
    'app_settings', columns: <String>['key', 'value'],
    where: 'key IN (?, ?, ?, ?)',
    whereArgs: const <Object?>[
      'sprint3a_adopted_count', 'sprint3a_added_count',
      'sprint3a_adoption_summary_acked', 'sprint3a_categories_seeded_v1',
    ],
  );
  final values = <String, String>{for (final row in rows) row['key'] as String: row['value'] as String};
  if (values['sprint3a_categories_seeded_v1'] != '1' ||
      values['sprint3a_adoption_summary_acked'] != '0') {
    return null;
  }
  return <String, int>{
    'adopted': int.tryParse(values['sprint3a_adopted_count'] ?? '') ?? 0,
    'added': int.tryParse(values['sprint3a_added_count'] ?? '') ?? 0,
  };
});

final categoryCountsProvider = FutureProvider.autoDispose<Map<String, int>>((ref) async {
  final repository = await ref.watch(classificationRepositoryProvider.future);
  return repository.categoryCounts();
});

final recentClassificationHistoryProvider = FutureProvider.autoDispose((ref) async {
  final repository = await ref.watch(classificationRepositoryProvider.future);
  return repository.recentClassificationHistory();
});

final classificationHistoryForProvider = FutureProvider.autoDispose.family((ref, String entityId) async {
  final repository = await ref.watch(classificationRepositoryProvider.future);
  return repository.classificationHistoryFor(entityId);
});

final workshopContactsProvider = FutureProvider.autoDispose
    .family<List<WorkshopContact>, WorkshopFilter>((ref, filter) async {
  final repository = await ref.watch(classificationRepositoryProvider.future);
  return repository.list(filter);
});

final importJobsProvider = FutureProvider.autoDispose<List<ImportJobRecord>>((ref) async {
  final repository = await ref.watch(importRepositoryProvider.future);
  return repository.listJobs();
});

final pendingDuplicateCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final repository = await ref.watch(importRepositoryProvider.future);
  return repository.pendingDuplicateCount();
});

/// Dashboard queries intentionally avoid hydrating phone, tag and profile rows.
final dashboardDecisionCountsProvider = FutureProvider.autoDispose<DashboardDecisionCounts>((ref) async {
  final db = await ref.watch(encryptedDatabaseProvider.future);
  return readDashboardDecisionCounts(db.database);
});

final dashboardContactCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.count();
});

final dashboardRecentContactsProvider = FutureProvider.autoDispose<List<Contact>>((ref) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.recentNames();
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

/// Fresh copy of one contact so profile screens never render a stale trust
/// level or phone status after an edit. Falls back to `null` on error; the
/// detail page keeps its route argument as the fallback value.
final contactDetailProvider = FutureProvider.autoDispose.family<Contact?, String>(
  (ref, entityId) async {
    final repository = await ref.watch(contactsRepositoryProvider.future);
    return repository.findById(entityId);
  },
);

final trustHistoryProvider = FutureProvider.autoDispose.family<List<TrustHistoryRecord>, String>(
  (ref, entityId) async {
    final repository = await ref.watch(contactsRepositoryProvider.future);
    return repository.trustHistoryFor(entityId);
  },
);

final phoneIdentityHistoryProvider = FutureProvider.autoDispose
    .family<List<PhoneIdentityHistoryRecord>, String>((ref, entityId) async {
  final repository = await ref.watch(contactsRepositoryProvider.future);
  return repository.phoneIdentityHistoryFor(entityId);
});
