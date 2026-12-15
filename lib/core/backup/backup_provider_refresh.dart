import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_providers.dart';

/// Discards cached database-backed state after the database is replaced.
/// The caller must invoke this only after a successful restore.
void refreshProvidersAfterRestore(ProviderContainer container) {
  container.invalidate(appSettingsRepositoryProvider);
  container.invalidate(defaultCountryCodeProvider);
  container.invalidate(contactsRepositoryProvider);
  container.invalidate(importRepositoryProvider);
  container.invalidate(numberTriageRepositoryProvider);
  container.invalidate(phoneSortingRepositoryProvider);
  container.invalidate(duplicateIntelligenceRepositoryProvider);
  container.invalidate(classificationRepositoryProvider);
  container.invalidate(classificationRulesRepositoryProvider);
  container.invalidate(dashboardContactCountProvider);
  container.invalidate(dashboardDecisionCountsProvider);
  container.invalidate(dashboardRecentContactsProvider);
  container.invalidate(contactsProvider);
  container.invalidate(archivedContactsProvider);
  container.invalidate(triageItemsProvider);
  container.invalidate(phoneSortingRowsProvider);
  container.invalidate(phoneSortingCountsProvider);
  container.invalidate(duplicateReviewSnapshotProvider);
  container.invalidate(pendingDuplicateCountProvider);
  container.invalidate(importJobsProvider);
  container.invalidate(classificationRulesListProvider);
  container.invalidate(classificationScanProvider);
  container.invalidate(categoryAdoptionSummaryProvider);
  container.invalidate(categoryCountsProvider);
  container.invalidate(recentClassificationHistoryProvider);
  container.invalidate(classificationHistoryForProvider);
  container.invalidate(workshopContactsProvider);
  container.invalidate(tagsProvider);
  container.invalidate(lifeDomainsProvider);
  container.invalidate(timelineEventsProvider);
  container.invalidate(timelineForEntityProvider);
  container.invalidate(ownershipHistoryProvider);
  container.invalidate(contactDetailProvider);
  container.invalidate(trustHistoryProvider);
  container.invalidate(phoneIdentityHistoryProvider);
}
