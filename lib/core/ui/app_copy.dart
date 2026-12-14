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
    RegExp(r'[٠-٩۰-۹]'), (match) {
      final character = match[0]!;
      final arabic = '٠١٢٣٤٥٦٧٨٩'.indexOf(character);
      return (arabic >= 0 ? arabic : '۰۱۲۳۴۵۶۷۸۹'.indexOf(character)).toString();
    });

String bulkNumber(int value) => value.toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]},');

String moreNumbers(int count) => switch (count) {
  0 => '',
  1 => 'رقم آخر',
  2 => 'رقمان آخران',
  _ when count % 100 >= 3 && count % 100 <= 10 => '${arabicDigits(count)} أرقام أخرى',
  _ => '${arabicDigits(count)} رقمًا آخر',
};

String localArabicTime(Object? value, {Duration? fixedOffset}) {
  final parsed = DateTime.tryParse(value?.toString() ?? '');
  if (parsed == null) return 'وقت غير متاح';
  final local = fixedOffset == null ? parsed.toLocal() : parsed.toUtc().add(fixedOffset);
  const months = ['يناير','فبراير','مارس','أبريل','مايو','يونيو','يوليو','أغسطس','سبتمبر','أكتوبر','نوفمبر','ديسمبر'];
  final hour = (local.hour + 11) % 12 + 1;
  final minute = local.minute.toString().padLeft(2, '0');
  return '${local.day} ${months[local.month - 1]} ${local.year} • $hour:$minute ${local.hour < 12 ? 'ص' : 'م'}';
}

String arabicKey(Object? key) => const {
  'display_name':'الاسم', 'organization':'المؤسسة', 'job_title':'المسمى الوظيفي',
  'city':'المدينة', 'email_domain':'نطاق البريد الإلكتروني', 'phone_syntax_class':'تصنيف الرقم',
  'phone_prefix':'بادئة الرقم', 'notes':'الملاحظات', 'contains':'يحتوي على',
  'starts_with':'يبدأ بـ', 'equals':'يساوي', 'honorific_match':'مطابقة اللقب',
  'committed':'معتمد', 'preview':'معاينة', 'rolled_back':'تم التراجع', 'failed':'فشل',
  'bulk':'إجراء جماعي', 'manual':'يدوي', 'app':'التطبيق', 'user':'المستخدم',
  'assigned':'إضافة', 'removed':'إزالة', 'moved':'نقل', 'cleared':'مسح',
  'assign':'إضافة', 'remove':'إزالة', 'move':'نقل', 'clear':'مسح', 'import':'استيراد',
  'rule':'قاعدة', 'suggestion':'اقتراح', 'active':'نشط', 'archived':'مؤرشف', 'inactive':'غير نشط',
  'ussdServiceCode':'كود خدمة', 'incomplete':'غير مكتمل', 'invalidUnverifiable':'غير صالح',
  'plausibleLocal':'صالح محلياً', 'plausibleInternational':'صالح دولياً',
}[key] ?? 'غير محدد';

String eventCopy(TimelineEventRecord event) {
  if (event.eventType == 'import_summary') {
    // Existing append-only events store a job ID. Never display it, even
    // when the legacy payload is malformed.
    final rows = RegExp(r'\brows:(\d+)\s*$').firstMatch(event.description)?[1];
    if (rows == null) return 'تم اعتماد الاستيراد';
    final count = rows.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]},');
    return 'تم استيراد $count صفاً';
  }
  if (event.eventType == 'phone_status_changed') return arabicKey(event.description);
  if (event.eventType != 'trust_changed') return event.description;
  final lines = event.description.split('\n');
  final levels = lines.first.split(' → ');
  if (levels.length != 2) return 'تغيير مستوى الثقة';
  lines.first = levels.map((value) => trustLevelArabicLabel(trustLevelFromValue(value))).join(' → ');
  return lines.join('\n');
}
