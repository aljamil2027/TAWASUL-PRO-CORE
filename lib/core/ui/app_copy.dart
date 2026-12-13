import 'package:material_ui/material_ui.dart';

import '../identity/identity_models.dart';

bool isArabic(BuildContext context) {
  return Localizations.localeOf(context).languageCode == 'ar';
}

String tr(BuildContext context, String arabic, String english) {
  return isArabic(context) ? arabic : english;
}

/// Arabic/English label for the Sprint 1 eight-state trust scale.
String trustLevelLabel(BuildContext context, TrustLevel level) {
  return switch (level) {
    TrustLevel.veryTrusted => tr(context, 'ثقة جداً', 'Very trusted'),
    TrustLevel.trusted => tr(context, 'ثقة', 'Trusted'),
    TrustLevel.unknown => tr(context, 'غير متأكد منه', 'Uncertain'),
    TrustLevel.suspicious => tr(context, 'غير ثقة', 'Untrusted'),
    TrustLevel.blocked => tr(context, 'غير ثقة مطلقاً', 'Never trust'),
    TrustLevel.needsFollowUp => tr(context, 'يحتاج متابعة (قديم)', 'Needs follow-up (legacy)'),
    TrustLevel.spam => tr(context, 'رسائل مزعجة (قديم)', 'Spam (legacy)'),
    TrustLevel.potentialFraud => tr(context, 'احتيال محتمل (قديم)', 'Potential fraud (legacy)'),
  };
}

/// Arabic/English label for a typed phone number.
String phoneTypeLabel(BuildContext context, PhoneType type) {
  return switch (type) {
    PhoneType.personal => tr(context, 'شخصي', 'Personal'),
    PhoneType.work => tr(context, 'عمل', 'Work'),
    PhoneType.home => tr(context, 'منزل', 'Home'),
    PhoneType.whatsapp => 'WhatsApp',
    PhoneType.secondary => tr(context, 'ثانوي', 'Secondary'),
    PhoneType.emergency => tr(context, 'طوارئ', 'Emergency'),
    PhoneType.fax => tr(context, 'فاكس', 'Fax'),
    PhoneType.unknown => tr(context, 'غير معروف', 'Unknown'),
  };
}

/// Arabic/English label for a phone lifecycle status.
String phoneStatusLabel(BuildContext context, PhoneStatus status) {
  return switch (status) {
    PhoneStatus.active => tr(context, 'نشط', 'Active'),
    PhoneStatus.inactive => tr(context, 'معطّل', 'Disabled'),
    PhoneStatus.archived => tr(context, 'مؤرشف', 'Archived'),
  };
}
