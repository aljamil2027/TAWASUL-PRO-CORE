import 'package:material_ui/material_ui.dart';

import '../identity/identity_models.dart';
import '../phone/phone_intelligence_engine.dart';

String syntaxLabel(PhoneSyntaxClass value) => switch (value) {
  PhoneSyntaxClass.ussdServiceCode => 'كود خدمة',
  PhoneSyntaxClass.plausibleLocal => 'صالح بنيوياً - محلي',
  PhoneSyntaxClass.plausibleInternational => 'صالح بنيوياً - دولي',
  PhoneSyntaxClass.incomplete => 'غير مكتمل',
  PhoneSyntaxClass.invalidUnverifiable => 'غير صالح',
};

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
    PhoneType.personal => tr(context, 'جوال', 'Personal'),
    PhoneType.work => tr(context, 'عمل', 'Work'),
    PhoneType.home => tr(context, 'منزل', 'Home'),
    PhoneType.whatsapp => tr(context, 'واتساب', 'WhatsApp'),
    PhoneType.secondary => tr(context, 'ثانوي', 'Secondary'),
    PhoneType.emergency => tr(context, 'طوارئ', 'Emergency'),
    PhoneType.fax => tr(context, 'فاكس', 'Fax'),
    PhoneType.unknown => tr(context, 'غير محدد', 'Unknown'),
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

String arabicDigits(Object value) => value.toString().replaceAllMapped(
    RegExp('[0-9]'), (match) => '٠١٢٣٤٥٦٧٨٩'[int.parse(match[0]!)]);

String moreNumbers(int count) => switch (count) {
  0 => '',
  1 => 'رقم آخر',
  2 => 'رقمان آخران',
  _ when count % 100 >= 3 && count % 100 <= 10 => '${arabicDigits(count)} أرقام أخرى',
  _ => '${arabicDigits(count)} رقمًا آخر',
};
