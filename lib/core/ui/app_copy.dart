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
    TrustLevel.veryTrusted => tr(context, 'موثوق جداً', 'Very trusted'),
    TrustLevel.trusted => tr(context, 'موثوق', 'Trusted'),
    TrustLevel.needsFollowUp => tr(context, 'يحتاج متابعة', 'Needs follow-up'),
    TrustLevel.unknown => tr(context, 'غير معروف', 'Unknown'),
    TrustLevel.suspicious => tr(context, 'مشكوك فيه', 'Suspicious'),
    TrustLevel.spam => tr(context, 'مزعج', 'Spam'),
    TrustLevel.blocked => tr(context, 'محظور', 'Blocked'),
    TrustLevel.potentialFraud => tr(context, 'احتيالي محتمل', 'Potential fraud'),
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
