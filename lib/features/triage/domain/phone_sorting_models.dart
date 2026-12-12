import '../../../core/phone/phone_intelligence_engine.dart';

class PhoneSortingEntity {
  final String id;
  final String displayName;

  const PhoneSortingEntity({required this.id, required this.displayName});
}

class PhoneSortingRecord {
  final String id;
  final String entityId;
  final String displayName;
  final String rawNumber;
  final String normalizedNumber;
  final String phoneType;
  final bool isActive;
  final String status;
  final PhoneIntelligenceResult intelligence;
  final Set<PhoneRelationFlag> relations;
  final PhoneLifecycleStatus lifecycle;

  const PhoneSortingRecord({
    required this.id,
    required this.entityId,
    required this.displayName,
    required this.rawNumber,
    required this.normalizedNumber,
    required this.phoneType,
    required this.isActive,
    required this.status,
    required this.intelligence,
    required this.relations,
    required this.lifecycle,
  });
}

enum PhoneSortingFilter {
  all,
  plausibleLocal,
  plausibleInternational,
  incomplete,
  ussd,
  invalid,
  duplicateSameEntity,
  sharedAcrossEntities,
  unlinked,
  archived,
  blocked,
  needsReview,
}

extension PhoneSortingFilterLabels on PhoneSortingFilter {
  String get arabicLabel => switch (this) {
        PhoneSortingFilter.all => 'الكل',
        PhoneSortingFilter.plausibleLocal => 'صالح بنيوياً - محلي',
        PhoneSortingFilter.plausibleInternational => 'صالح بنيوياً - دولي',
        PhoneSortingFilter.incomplete => 'غير مكتمل',
        PhoneSortingFilter.ussd => 'أكواد خدمات USSD',
        PhoneSortingFilter.invalid => 'غير صالح',
        PhoneSortingFilter.duplicateSameEntity => 'مكرر لنفس الشخص',
        PhoneSortingFilter.sharedAcrossEntities => 'مشترك بين أشخاص',
        PhoneSortingFilter.unlinked => 'غير مرتبط',
        PhoneSortingFilter.archived => 'مؤرشف / قديم',
        PhoneSortingFilter.blocked => 'محظور',
        PhoneSortingFilter.needsReview => 'يحتاج مراجعة',
      };

  bool matches(PhoneSortingRecord row) => switch (this) {
        PhoneSortingFilter.all => true,
        PhoneSortingFilter.plausibleLocal => row.intelligence.syntaxClass == PhoneSyntaxClass.plausibleLocal,
        PhoneSortingFilter.plausibleInternational => row.intelligence.syntaxClass == PhoneSyntaxClass.plausibleInternational,
        PhoneSortingFilter.incomplete => row.intelligence.syntaxClass == PhoneSyntaxClass.incomplete,
        PhoneSortingFilter.ussd => row.intelligence.syntaxClass == PhoneSyntaxClass.ussdServiceCode,
        PhoneSortingFilter.invalid => row.intelligence.syntaxClass == PhoneSyntaxClass.invalidUnverifiable,
        PhoneSortingFilter.duplicateSameEntity => row.relations.contains(PhoneRelationFlag.duplicateSameEntity),
        PhoneSortingFilter.sharedAcrossEntities => row.relations.contains(PhoneRelationFlag.sharedAcrossEntities),
        PhoneSortingFilter.unlinked => row.lifecycle == PhoneLifecycleStatus.unlinked,
        PhoneSortingFilter.archived => row.lifecycle == PhoneLifecycleStatus.archived,
        PhoneSortingFilter.blocked => row.lifecycle == PhoneLifecycleStatus.blocked,
        PhoneSortingFilter.needsReview => row.lifecycle == PhoneLifecycleStatus.needsReview,
      };
}
